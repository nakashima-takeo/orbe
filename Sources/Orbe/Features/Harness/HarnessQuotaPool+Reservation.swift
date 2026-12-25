import Foundation

extension HarnessQuotaPool {
  static func matchesPool(kind: HarnessAgentKind, poolId: String, model: String?) -> Bool {
    let id = poolId.lowercased()
    let lowered = model?.lowercased()
    switch kind {
    case .claude:
      if poolId == claudeBasePoolId { return true }
      guard let lowered, let suffix = claudeModelSuffix(of: poolId) else { return false }
      return lowered.contains(suffix)
    case .codex:
      if poolId == codexBasePoolId { return true }
      guard let lowered else { return false }
      let base = codexBaseModel(lowered)
      return id == base || id == "limit:\(base)"
    case .agy:
      let wantsThirdParty = lowered.map(HarnessCLIQuota.isAgyThirdPartyModel) ?? false
      let markers = wantsThirdParty ? ["3p", "claude", "gpt"] : ["gemini"]
      return markers.contains { id.contains($0) }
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
    applicablePools: [HarnessQuotaPool],
    reservedPools: Set<HarnessQuotaPoolKey>
  ) -> [String] {
    let reservedIds = Set(reservedPools.filter { $0.kind == kind }.map(\.poolId))
    guard !reservedIds.isEmpty else { return [] }
    let applicableIds = applicablePools.map(\.id)
    var result = applicableIds.filter { reservedIds.contains($0) }
    let hasDedicatedCodexPool =
      kind == .codex && applicableIds.contains { $0 != codexBasePoolId }
    let extra = reservedIds.subtracting(applicableIds).filter { poolId in
      if hasDedicatedCodexPool, poolId == codexBasePoolId { return false }
      return matchesPool(kind: kind, poolId: poolId, model: model)
    }
    result += extra.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    return result
  }
}
