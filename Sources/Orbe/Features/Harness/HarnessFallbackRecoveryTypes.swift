import Foundation

struct ActiveTurnBudget: Equatable {
  let originalDeliveries: [HarnessDelivery]
  var steeredDeliveries: [HarnessDelivery] = []
  let turnStartCommittedCount: Int
  let startedAt: Date
  let startedUptime: TimeInterval
  var hasProgress: Bool
  var handoffTokenAtLastPrompt: UInt64?
  var unidentifiedLimits: [AgyTarget: Limit] = [:]

  struct AgyTarget: Hashable {
    let adapter: HarnessAdapterCommand
    let model: String?
  }

  struct ActiveUnidentifiedLimits: Equatable {
    var exact: [String: HarnessFallbackExhaustedCandidateReason] = [:]
    var defaultReason: HarnessFallbackExhaustedCandidateReason?

    mutating func record(
      _ reason: HarnessFallbackExhaustedCandidateReason, forModel model: String?
    ) {
      if HarnessCLIQuota.isAgyDefaultModel(model) {
        defaultReason = Self.merged(defaultReason, reason)
      } else if let model {
        exact[model] = Self.merged(exact[model], reason)
      }
    }

    func reason(
      for candidate: HarnessFallbackCandidateKey
    ) -> HarnessFallbackExhaustedCandidateReason? {
      guard candidate.kind == .agy else { return nil }
      return reason(forModel: candidate.model)
    }

    func reason(forModel model: String?) -> HarnessFallbackExhaustedCandidateReason? {
      if let model, let exactReason = exact[model] { return exactReason }
      if let defaultReason, HarnessCLIQuota.agyTargetFamily(for: model) == "gemini" {
        return defaultReason
      }
      return nil
    }

    private static func merged(
      _ existing: HarnessFallbackExhaustedCandidateReason?,
      _ incoming: HarnessFallbackExhaustedCandidateReason
    ) -> HarnessFallbackExhaustedCandidateReason {
      guard let existing else { return incoming }
      switch (existing, incoming) {
      case (.quotaExhausted(_, let first?), .quotaExhausted(_, let second?)):
        return .quotaExhausted(poolLabel: nil, resetAtMs: max(first, second))
      case (.quotaExhausted(_, .some), _):
        return existing
      case (_, .quotaExhausted(_, .some)):
        return incoming
      case (.quotaExhausted(_, nil), _), (_, .quotaExhausted(_, nil)):
        return .quotaExhausted(poolLabel: nil, resetAtMs: nil)
      default:
        return existing
      }
    }
  }

  enum Limit: Equatable {
    case manualRetry
    case until(Date)
    case query(after: UInt64)

    func exclusion(at now: Date, confirmed: UInt64) -> HarnessFallbackExhaustedCandidateReason? {
      switch self {
      case .manualRetry: .manualRetryRequired
      case .until(let date):
        date > now ? .quotaExhausted(poolLabel: nil, resetAtMs: date.millisSince1970) : nil
      case .query(let serial):
        confirmed > serial ? nil : .quotaExhausted(poolLabel: nil, resetAtMs: nil)
      }
    }
  }
}

struct CandidateYieldPair: Hashable {
  let from: HarnessFallbackCandidateKey
  let to: HarnessFallbackCandidateKey
}

struct FallbackCycleLedger: Equatable {
  var triedCandidates: Set<HarnessFallbackCandidateKey> = []
  var yieldedPairs: Set<CandidateYieldPair> = []
  var verifiedAgyQuota: HarnessVerifiedAgyQuota?
  var verifiedAgyModel: String?
  var verifiedModels: [HarnessFallbackCandidateKey: String?] = [:]
  var runtimeExceededCandidates: Set<HarnessFallbackCandidateKey> = []
  var runtimeExceededKinds: Set<HarnessAgentKind> = []
  var failureReasons: [HarnessFallbackCandidateKey: HarnessFallbackExhaustedCandidateReason] = [:]
  var unidentifiedReasons: [HarnessFallbackCandidateKey: HarnessFallbackExhaustedCandidateReason] =
    [:]

  var switchFailedCandidates: Set<HarnessFallbackCandidateKey> {
    Set(
      failureReasons.compactMap { key, reason in
        if case .switchFailed = reason { return key }
        return nil
      })
  }

  func hasTried(_ candidate: HarnessFallbackCandidate) -> Bool {
    triedCandidates.contains(candidate.key)
  }

  mutating func markTried(kind: HarnessAgentKind, model: String?) {
    if let model {
      triedCandidates.insert(HarnessFallbackCandidateKey(kind: kind, model: model))
    }
  }

  mutating func markRuntimeExceeded(kind: HarnessAgentKind, model: String?) {
    markTried(kind: kind, model: model)
    if let model {
      runtimeExceededCandidates.insert(HarnessFallbackCandidateKey(kind: kind, model: model))
    } else {
      runtimeExceededKinds.insert(kind)
    }
  }

  func isRuntimeExceeded(_ candidate: HarnessFallbackCandidate) -> Bool {
    if runtimeExceededCandidates.contains(candidate.key) { return true }
    guard runtimeExceededKinds.contains(candidate.kind) else { return false }
    if candidate.kind == .agy {
      return HarnessCLIQuota.agyTargetFamily(for: candidate.model) == "gemini"
    }
    return true
  }

  mutating func recordYield(
    from candidate: HarnessFallbackCandidateKey, to preferred: HarnessFallbackCandidateKey,
    model: String?
  ) -> Bool {
    let forward = CandidateYieldPair(from: candidate, to: preferred)
    let reverse = CandidateYieldPair(from: preferred, to: candidate)
    guard !yieldedPairs.contains(forward), !yieldedPairs.contains(reverse) else { return false }
    yieldedPairs.insert(forward)
    verifiedModels.updateValue(model, forKey: candidate)
    triedCandidates.remove(candidate)
    return true
  }

  mutating func recordUnavailability(
    of candidate: HarnessFallbackCandidateKey, evaluation: HarnessCandidateEvaluation,
    threshold: HarnessFallbackThreshold
  ) {
    guard
      let reason = HarnessFallbackExhaustedCandidateReason(
        evaluation: evaluation, threshold: threshold)
    else { return }
    failureReasons[candidate] = reason
    if reason.isRecoverableQuota {
      markRuntimeExceeded(kind: candidate.kind, model: candidate.model)
    }
  }
}

extension HarnessFallbackCandidateKey {
  var isClaudeDefault: Bool { kind == .claude && model == "default" }
}

struct RecoveryPolicyChangeSet: Equatable, Sendable {
  private(set) var adapterChangedKinds: Set<HarnessAgentKind> = []
  private var evaluatesNonClaudeDefault = false
  private var suppressionBypass: SuppressionBypass = .none
  private(set) var hasUsageTrigger = false

  private enum SuppressionBypass: Int, Comparable, Equatable, Sendable {
    case none = 0
    case claudeDefault = 1
    case all = 2

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  init(_ reason: HarnessFallbackPolicyChangeReason) {
    switch reason {
    case .usage:
      evaluatesNonClaudeDefault = true
      hasUsageTrigger = true
    case .adapterConfiguration(let kinds):
      adapterChangedKinds = kinds
      evaluatesNonClaudeDefault = true
    case .modelOptions(.claude):
      suppressionBypass = .claudeDefault
    case .config(.fallbackPriorities):
      evaluatesNonClaudeDefault = true
      suppressionBypass = .none
    case .modelOptions, .settings, .config:
      evaluatesNonClaudeDefault = true
      suppressionBypass = .all
    }
  }

  mutating func formUnion(_ other: Self) {
    adapterChangedKinds.formUnion(other.adapterChangedKinds)
    evaluatesNonClaudeDefault = evaluatesNonClaudeDefault || other.evaluatesNonClaudeDefault
    suppressionBypass = max(suppressionBypass, other.suppressionBypass)
    hasUsageTrigger = hasUsageTrigger || other.hasUsageTrigger
  }

  func evaluates(_ candidate: HarnessFallbackCandidateKey) -> Bool {
    evaluatesNonClaudeDefault || candidate.isClaudeDefault
  }

  func preservesSuppression(of candidate: HarnessFallbackCandidateKey) -> Bool {
    suppressionBypass < (candidate.isClaudeDefault ? .claudeDefault : .all)
  }
}

enum RecoveryProbeTrigger: Equatable, Sendable {
  case timer
  case policyChange(RecoveryPolicyChangeSet)
}

struct HarnessRecoveryTiming: Equatable, Sendable {
  var resetBufferSeconds: TimeInterval = 5
  var unknownResetInterval: TimeInterval = 300
  var backoffIntervals: [TimeInterval] = [60, 180, 300]
  var claudeQuotaVerifyTimeout: TimeInterval = 8

  static let `default` = HarnessRecoveryTiming()

  func nextProbeDate(
    recoveryDates: [Date?], backoffStep: Int, isInitial: Bool, now: Date
  ) -> Date {
    let future = recoveryDates.compactMap { $0 }.filter { $0 > now }
    let hasUnknownOrElapsed = recoveryDates.contains { $0 == nil || $0! <= now }
    let earliest = future.min().map { $0.addingTimeInterval(resetBufferSeconds) }
    if isInitial {
      guard let earliest else {
        let onlyElapsed = !recoveryDates.isEmpty && !recoveryDates.contains { $0 == nil }
        return now.addingTimeInterval(onlyElapsed ? resetBufferSeconds : unknownResetInterval)
      }
      return hasUnknownOrElapsed
        ? min(earliest, now.addingTimeInterval(unknownResetInterval)) : earliest
    }
    let backoff =
      backoffIntervals.isEmpty
      ? unknownResetInterval
      : backoffIntervals[min(max(0, backoffStep), backoffIntervals.count - 1)]
    let backoffDate = now.addingTimeInterval(backoff)
    guard let earliest else { return backoffDate }
    if !hasUnknownOrElapsed, earliest > backoffDate { return earliest }
    return min(earliest, backoffDate)
  }
}

typealias HarnessRecoveryTimerScheduler =
  @MainActor (_ fireAt: Date, _ onFire: @escaping @MainActor () -> Void) -> @MainActor () -> Void

struct HarnessAutoFallbackReason: Equatable, Sendable {
  let trigger: HarnessHandoffTrigger
  let poolLabel: String?
  let thresholdPercent: Int?
  let resetAtMs: Int64?

  func meta(recoveredFromWait: Bool, candidateRank: Int?) -> HarnessHandoffReasonMeta {
    HarnessHandoffReasonMeta(
      poolLabel: poolLabel, thresholdPercent: thresholdPercent, resetAtMs: resetAtMs,
      recoveredFromWait: recoveredFromWait, candidateRank: candidateRank)
  }
}

struct HarnessSessionRecoveryWait {
  struct ResumeTarget {
    let sessionId: String
    let command: HarnessAdapterCommand
  }

  let generation: UInt64
  let agyResumeTarget: ResumeTarget?
  var inProgressTurn: ActiveTurnBudget?
  let reason: HarnessAutoFallbackReason
  var detail: HarnessFallbackExhaustedDetail
  var nextProbeAt: Date
  var needsWaitingEntry = true
  var backoffStep = 0
  var baselineUsable: [HarnessFallbackCandidateKey: Bool]
  var excludedUntilTimer: Set<HarnessFallbackCandidateKey>
  var excludedFromUsageProbeUntilTimer: Set<HarnessFallbackCandidateKey> = []
  var usageSuppressionReleasedDuringProbe: Set<HarnessAgentKind> = []
  var pendingProbe: RecoveryProbeTrigger?
  var isProbing = false
  var isPausedForManualSwitch = false
  var deferredPolicyChange: RecoveryPolicyChangeSet?
  var cancelTimer: (@MainActor () -> Void)?
  var activeProbeCanceller: (@MainActor () -> Void)?
  var activeVerifyKind: HarnessAgentKind?
  var activeVerifyCanceller: (@MainActor () -> Void)?

  var earliestRecoveryAt: Date? { detail.earliestRecoveryAt }

  mutating func releaseUsageSuppression(for reason: HarnessFallbackPolicyChangeReason) {
    let kinds: Set<HarnessAgentKind>
    switch reason {
    case .usage(let kind, isManual: true):
      kinds = [kind]
    case .adapterConfiguration(let changedKinds):
      kinds = changedKinds
      excludedUntilTimer = excludedUntilTimer.filter { !kinds.contains($0.kind) }
    default:
      return
    }
    excludedFromUsageProbeUntilTimer = excludedFromUsageProbeUntilTimer.filter {
      !kinds.contains($0.kind)
    }
    if isProbing { usageSuppressionReleasedDuringProbe.formUnion(kinds) }
  }
}

struct HarnessRecoveryWaitSnapshot: Equatable, Sendable {
  let earliestRecoveryAt: Date?
}

enum HarnessTurnQuotaHandling {
  case continueTurn
  case suspended
  case finish(HarnessTurnResult)
  case notApplicable
}

enum HarnessPreTurnFallbackOutcome: Equatable {
  case proceed(agyManualRetry: HarnessAgyManualRetry? = nil)
  case handled
}
