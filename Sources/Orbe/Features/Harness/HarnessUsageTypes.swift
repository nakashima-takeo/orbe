import Foundation

struct HarnessContextCost: Equatable, Sendable {
  let amount: Double
  let currency: String
}

struct HarnessContextUsage: Equatable, Sendable {
  let usedTokens: Int64
  let contextWindowSize: Int64
  let cost: HarnessContextCost?

  var usageFraction: Double {
    guard contextWindowSize > 0 else { return 0 }
    return min(max(Double(usedTokens) / Double(contextWindowSize), 0), 1)
  }

  var usagePercent: Int {
    Int((usageFraction * 100).rounded())
  }
}

enum HarnessQuotaWindowStatus: Equatable, Sendable {
  case ok
  case warning
  case exceeded
}

struct HarnessQuotaWindow: Equatable, Sendable {
  let usedFraction: Double?
  let resetsAt: Date?
  let status: HarnessQuotaWindowStatus?
  let manualRetrySerial: UInt64?

  init?(
    usedFraction: Double?,
    resetsAt: Date?,
    status: HarnessQuotaWindowStatus?, manualRetrySerial: UInt64? = nil
  ) {
    let clamped: Double? = usedFraction.flatMap { value in
      value.isFinite ? min(max(value, 0), 1) : nil
    }
    guard clamped != nil || status == .exceeded else { return nil }
    self.usedFraction = clamped
    self.resetsAt = resetsAt
    self.status = status
    self.manualRetrySerial =
      resetsAt == nil && Self.reaches(usedFraction: clamped, status: status, threshold: .minimum)
      ? manualRetrySerial : nil
  }

  var usedPercent: Int? {
    Self.usedPercent(for: usedFraction)
  }

  static func usedPercent(for fraction: Double?) -> Int? {
    fraction.map { Int(($0 * 100).rounded()) }
  }

  static func reaches(
    usedFraction: Double?, status: HarnessQuotaWindowStatus?, threshold: HarnessFallbackThreshold
  ) -> Bool {
    if threshold == .limitOnly { return status == .exceeded || (usedFraction ?? 0) >= 1.0 }
    return status == .exceeded || (usedPercent(for: usedFraction) ?? 0) >= threshold.rawValue
  }

  func isExpired(at now: Date) -> Bool {
    guard let resetsAt else { return false }
    return resetsAt <= now
  }

  var isExhausted: Bool { status == .exceeded || (usedFraction ?? 0) >= 1.0 }

  func reaches(threshold: HarnessFallbackThreshold) -> Bool {
    Self.reaches(usedFraction: usedFraction, status: status, threshold: threshold)
  }
}

struct HarnessQuotaPool: Equatable, Sendable, Identifiable {
  enum Slot: Equatable, Sendable {
    case fiveHour
    case weekly
  }

  enum Meter: Hashable, Sendable {
    case fiveHour
    case weekly
    case weeklyOverageIncluded
  }

  let id: String
  let isInferredID: Bool
  let label: String?
  let fiveHour: HarnessQuotaWindow?
  private let standardWeekly: HarnessQuotaWindow?
  let weeklyOverageIncluded: HarnessQuotaWindow?

  var weekly: HarnessQuotaWindow? { standardWeekly ?? weeklyOverageIncluded }

  init(
    id: String,
    label: String?,
    fiveHour: HarnessQuotaWindow?,
    weekly: HarnessQuotaWindow?,
    weeklyOverageIncluded: HarnessQuotaWindow? = nil, isInferredID: Bool = false
  ) {
    self.id = id
    self.isInferredID = isInferredID
    self.label = label
    self.fiveHour = fiveHour
    self.standardWeekly = weekly
    self.weeklyOverageIncluded = weeklyOverageIncluded
  }

  var agyFamily: String? { Self.agyFamily(id: id, label: label) }

  static func agyFamily(id: String, label: String? = nil) -> String? {
    let name = "\(id) \(label ?? "")".lowercased()
    if ["3p", "third-party", "third_party", "third party"].contains(where: { name.contains($0) }) {
      return "3p"
    }
    return HarnessCLIQuota.agyFamily(for: name)
  }

  var hasAnyWindow: Bool { fiveHour != nil || weekly != nil }

  var windows: [HarnessQuotaWindow] { [fiveHour, weekly].compactMap { $0 } }
  var isExhausted: Bool { windows.contains(where: \.isExhausted) }
  var exhaustedWindows: [HarnessQuotaWindow] { windows.filter(\.isExhausted) }

  func reaches(threshold: HarnessFallbackThreshold) -> Bool {
    windows.contains { $0.reaches(threshold: threshold) }
  }

  func pruningExpired(at now: Date) -> HarnessQuotaPool? {
    let live: (HarnessQuotaWindow?) -> HarnessQuotaWindow? = { window in
      window.flatMap { $0.isExpired(at: now) ? nil : $0 }
    }
    let next = HarnessQuotaPool(
      id: id, label: label, fiveHour: live(fiveHour), weekly: live(standardWeekly),
      weeklyOverageIncluded: live(weeklyOverageIncluded), isInferredID: isInferredID)
    return next.hasAnyWindow ? next : nil
  }

  func clearingManualLimit(_ serials: [Meter: UInt64]) -> HarnessQuotaPool {
    func keep(_ window: HarnessQuotaWindow?, _ meter: Meter) -> HarnessQuotaWindow? {
      guard let serial = serials[meter], window?.manualRetrySerial == serial else { return window }
      return nil
    }
    return HarnessQuotaPool(
      id: id, label: label, fiveHour: keep(fiveHour, .fiveHour),
      weekly: keep(standardWeekly, .weekly),
      weeklyOverageIncluded: weeklyOverageIncluded, isInferredID: isInferredID)
  }

  func replacing(_ meter: Meter, with window: HarnessQuotaWindow) -> HarnessQuotaPool {
    HarnessQuotaPool(
      id: id, label: label,
      fiveHour: meter == .fiveHour ? window : fiveHour,
      weekly: meter == .weekly ? window : standardWeekly,
      weeklyOverageIncluded: meter == .weeklyOverageIncluded ? window : weeklyOverageIncluded,
      isInferredID: isInferredID)
  }

  func identified(by pool: Self) -> Self {
    Self(
      id: pool.id, label: pool.label ?? label, fiveHour: fiveHour, weekly: standardWeekly,
      weeklyOverageIncluded: weeklyOverageIncluded, isInferredID: pool.isInferredID)
  }

  var agyWindows: [Meter: HarnessQuotaWindow] {
    [.fiveHour: fiveHour, .weekly: weekly].compactMapValues { $0 }
  }
}

extension [HarnessQuotaPool] {
  func matching(_ pool: HarnessQuotaPool) -> Int? {
    if let exact = firstIndex(where: { $0.id == pool.id }) { return exact }
    guard let family = pool.agyFamily else { return nil }
    let poolIsShared = pool.isAgySharedFamilyPool(family: family)
    let poolTokens = poolIsShared ? [] : pool.agySpecificTokens(family: family)
    let matches = indices.filter { index in
      let candidate = self[index]
      guard candidate.agyFamily == family, pool.isInferredID || candidate.isInferredID else {
        return false
      }
      if poolIsShared || candidate.isAgySharedFamilyPool(family: family) { return true }
      return !poolTokens.isEmpty && candidate.agySpecificTokens(family: family) == poolTokens
    }
    return matches.count == 1 ? matches.first : nil
  }
}

enum HarnessOverageAvailability: Equatable, Sendable {
  case available
  case exhausted
  case unavailable
}

struct HarnessOverageMeter: Equatable, Sendable {
  let id: String
  let label: String?
  let used: Double?
  let limit: Double?
  let remaining: Double?
  let unit: String?
  let usedFraction: Double?
  let resetsAt: Date?
  let status: HarnessQuotaWindowStatus?
}

struct HarnessOverageRuntimeRejection: Equatable, Sendable {
  static let fallbackTTL: TimeInterval = 300

  let rejectedAt: Date
  let scopedPoolIds: Set<String>
  let expiresAt: Date
}

struct HarnessOverageQuota: Equatable, Sendable {
  let poolId: String
  let label: String?
  let description: String?
  let availability: HarnessOverageAvailability
  let isUnlimited: Bool
  let meters: [HarnessOverageMeter]
  var runtimeRejection: HarnessOverageRuntimeRejection?
}

struct HarnessQuotaExhaustionSummary: Equatable, Sendable {
  let applicablePools: [HarnessQuotaPool]
  let exhaustedPools: [HarnessQuotaPool]
  let recoveryAt: Date?

  var isExhausted: Bool { !exhaustedPools.isEmpty }

  init(applicablePools: [HarnessQuotaPool]) {
    self.applicablePools = applicablePools
    let exhausted = applicablePools.filter(\.isExhausted)
    self.exhaustedPools = exhausted
    let resets = exhausted.flatMap(\.exhaustedWindows).map(\.resetsAt)
    if resets.isEmpty || resets.contains(where: { $0 == nil }) {
      self.recoveryAt = nil
    } else {
      self.recoveryAt = resets.compactMap { $0 }.max()
    }
  }
}

enum HarnessQuotaLoadState: Equatable, Sendable {
  case idle
  case loading
  case loaded
  case unavailable
}

struct HarnessCLIQuota: Equatable, Sendable, Identifiable {
  let kind: HarnessAgentKind
  let state: HarnessQuotaLoadState
  let pools: [HarnessQuotaPool]
  let updatedAt: Date?
  let isRefreshing: Bool
  let isPartial: Bool
  let overage: HarnessOverageQuota?

  var id: HarnessAgentKind { kind }

  init(
    kind: HarnessAgentKind,
    state: HarnessQuotaLoadState,
    pools: [HarnessQuotaPool],
    updatedAt: Date?,
    isRefreshing: Bool,
    overage: HarnessOverageQuota? = nil, isPartial: Bool = false
  ) {
    self.isPartial = isPartial
    self.kind = kind
    self.state = state
    self.pools = pools
    self.updatedAt = updatedAt
    self.isRefreshing = isRefreshing
    self.overage = overage
  }

  static func idle(_ kind: HarnessAgentKind) -> HarnessCLIQuota {
    HarnessCLIQuota(kind: kind, state: .idle, pools: [], updatedAt: nil, isRefreshing: false)
  }

  static func unavailable(_ kind: HarnessAgentKind) -> HarnessCLIQuota {
    HarnessCLIQuota(kind: kind, state: .unavailable, pools: [], updatedAt: nil, isRefreshing: false)
  }

  func activePools(at now: Date) -> [HarnessQuotaPool] {
    pools.compactMap { $0.pruningExpired(at: now) }
  }

  func primaryPool(
    forModel modelId: String? = nil,
    hints: HarnessQuotaModelHints,
    at now: Date? = nil
  ) -> HarnessQuotaPool? {
    if let first = applicablePools(forModel: modelId, hints: hints, at: now).first { return first }
    guard modelId == nil else { return nil }
    return candidatePools(at: now).first
  }

  func applicablePools(
    forModel modelId: String?,
    hints: HarnessQuotaModelHints,
    at now: Date? = nil
  ) -> [HarnessQuotaPool] {
    let candidates = candidatePools(at: now)
    guard !candidates.isEmpty else { return [] }
    let model = modelId?.lowercased()
    switch kind {
    case .claude:
      var result = candidates.filter { $0.id == HarnessQuotaPool.claudeBasePoolId }
      result += candidates.filter { pool in
        pool.id != HarnessQuotaPool.claudeBasePoolId
          && HarnessQuotaPool.matchesPool(kind: kind, poolId: pool.id, model: modelId, hints: hints)
      }
      if !result.isEmpty { return result }
      return candidates.first { HarnessQuotaPool.claudeModelSuffix(of: $0.id) == nil }
        .map { [$0] } ?? []
    case .codex:
      if let model {
        let base = HarnessQuotaPool.codexBaseModel(model)
        if let matched = candidates.first(where: { pool in
          let id = pool.id.lowercased()
          return id == base || id == "limit:\(base)"
        }) {
          return [matched]
        }
      }
      let fallback =
        candidates.first { $0.id == HarnessQuotaPool.codexBasePoolId } ?? candidates.first
      return fallback.map { [$0] } ?? []
    case .agy:
      return applicableAgyPools(forModel: model, candidates: candidates)
    }
  }

  func isRuntimeOverageRejectionActive(
    forModel modelId: String?,
    hints: HarnessQuotaModelHints,
    at now: Date
  ) -> Bool {
    guard let overage, overage.availability == .exhausted,
      let rejection = overage.runtimeRejection, now < rejection.expiresAt
    else { return false }
    guard !rejection.scopedPoolIds.isEmpty else { return true }
    var candidatePoolIds = Set(applicablePools(forModel: modelId, hints: hints, at: nil).map(\.id))
    if candidatePoolIds.isEmpty {
      candidatePoolIds = HarnessQuotaPool.knownBasePoolIds(kind: kind)
    }
    return rejection.scopedPoolIds.isSubset(of: candidatePoolIds)
  }

  func exhaustionSummary(
    forModel modelId: String?,
    hints: HarnessQuotaModelHints,
    at now: Date? = nil
  ) -> HarnessQuotaExhaustionSummary {
    HarnessQuotaExhaustionSummary(
      applicablePools: applicablePools(forModel: modelId, hints: hints, at: now))
  }

  func hasExpiredWindow(at now: Date) -> Bool {
    pools.contains { pool in
      (pool.fiveHour?.isExpired(at: now) ?? false) || (pool.weekly?.isExpired(at: now) ?? false)
    }
  }

  private func candidatePools(at now: Date?) -> [HarnessQuotaPool] {
    now.map { activePools(at: $0) } ?? pools.filter(\.hasAnyWindow)
  }

  static func agyFamily(for model: String?) -> String? {
    guard let model = model?.lowercased() else { return nil }
    if isAgyThirdPartyModel(model) { return "3p" }
    return model.contains("gemini") ? "gemini" : nil
  }

  static func isAgyThirdPartyModel(_ model: String) -> Bool {
    if ["claude", "gpt", "openai", "anthropic"].contains(where: { model.contains($0) }) {
      return true
    }
    let leaf = model.split(separator: "/").last.map(String.init) ?? model
    return ["o1", "o3", "o4"].contains { leaf.hasPrefix($0) }
  }
}
