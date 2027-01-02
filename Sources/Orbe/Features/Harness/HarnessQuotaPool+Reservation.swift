import Foundation

struct HarnessQuotaModelHints: Equatable, Sendable {
  fileprivate static let claudeFamilies: Set<String> = ["opus", "sonnet", "haiku"]
  let claudeDefaultDescription: String?
  fileprivate let claudeDefaultModel: String?

  static let empty = Self(claudeDefaultDescription: nil)

  init(claudeDefaultDescription: String? = nil) {
    let description = TextSanitizer.sanitizeOptionalTitle(claudeDefaultDescription)
    self.claudeDefaultDescription = description
    claudeDefaultModel = description.map { text in
      let lowered = text.lowercased()
      let family = lowered.split { !($0.isASCII && $0.isLetter) }.first {
        Self.claudeFamilies.contains(String($0))
      }
      return family.map(String.init) ?? lowered
    }
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.claudeDefaultModel == rhs.claudeDefaultModel
  }

  init(claudeChoice: HarnessModelChoice?) {
    let raw = claudeChoice?.options.first(where: { $0.value == "default" })?.description
    self.init(claudeDefaultDescription: raw)
  }

  func overriding(with claudeChoice: HarnessModelChoice?) -> Self {
    guard let claudeChoice, !claudeChoice.options.isEmpty else { return self }
    return Self(claudeChoice: claudeChoice)
  }

  @MainActor
  static func connectedClaude(
    for session: HarnessSession, in hub: HarnessHub
  ) -> Self? {
    guard !hub.closing, session.kind == .claude, session.process == .ready,
      let connection = session.connection,
      let choice = hub.verifiedModelChoice(for: .claude, validFor: connection.probeSource)
        ?? session.currentModelChoice,
      !choice.options.isEmpty
    else { return nil }
    return Self(claudeChoice: choice)
  }
}

extension HarnessQuotaPool {
  static func effectiveQuotaModel(
    kind: HarnessAgentKind,
    model: String?,
    hints: HarnessQuotaModelHints
  ) -> String? {
    guard let model else { return nil }
    if kind == .claude, model == "default" { return hints.claudeDefaultModel }
    return model
  }

  static func matchesPool(
    kind: HarnessAgentKind,
    poolId: String,
    model: String?,
    hints: HarnessQuotaModelHints
  ) -> Bool {
    let id = poolId.lowercased()
    let lowered = effectiveQuotaModel(kind: kind, model: model, hints: hints)?.lowercased()
    switch kind {
    case .claude:
      if poolId == claudeBasePoolId { return true }
      guard let lowered, let suffix = claudeModelSuffix(of: poolId)?.lowercased() else {
        return false
      }
      if model == "default", HarnessQuotaModelHints.claudeFamilies.contains(suffix) {
        return lowered == suffix
      }
      return lowered.contains(suffix)
    case .codex:
      if poolId == codexBasePoolId { return true }
      guard let lowered else { return false }
      let base = codexBaseModel(lowered)
      return id == base || id == "limit:\(base)"
    case .agy:
      guard let targetFamily = HarnessCLIQuota.agyTargetFamily(for: lowered) else {
        return false
      }
      return HarnessQuotaPool.agyFamily(id: poolId) == targetFamily
    }
  }

  static func knownBasePoolIds(kind: HarnessAgentKind) -> Set<String> {
    switch kind {
    case .claude: [claudeBasePoolId]
    case .codex: [codexBasePoolId]
    case .agy: []
    }
  }

  static func codexBaseModel(_ lowered: String) -> String {
    lowered.split(separator: "[", maxSplits: 1).first
      .map { $0.trimmingCharacters(in: .whitespaces) } ?? lowered
  }

  static func reservedPoolIdsForModel(
    kind: HarnessAgentKind,
    model: String?,
    hints: HarnessQuotaModelHints,
    applicablePools: [HarnessQuotaPool],
    reservedPools: Set<HarnessQuotaPoolKey>,
    knownPoolIds: Set<String> = []
  ) -> [String] {
    let reservedIds = Set(reservedPools.filter { $0.kind == kind }.map(\.poolId))
    guard !reservedIds.isEmpty else { return [] }
    let applicableIds = applicablePools.map(\.id)
    var result = applicableIds.filter { reservedIds.contains($0) }
    let hasDedicatedCodexPool =
      kind == .codex && applicableIds.contains { $0 != codexBasePoolId }
    let extra = reservedIds.subtracting(applicableIds).subtracting(knownPoolIds).filter { poolId in
      if hasDedicatedCodexPool, poolId == codexBasePoolId { return false }
      return matchesPool(kind: kind, poolId: poolId, model: model, hints: hints)
    }
    result += extra.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    return result
  }
}
