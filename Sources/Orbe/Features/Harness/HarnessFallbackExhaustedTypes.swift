import Foundation

enum HarnessFallbackExhaustedCandidateReason: Equatable, Sendable {
  case quotaExhausted(poolLabel: String?, resetAtMs: Int64?)
  case thresholdReached(poolLabel: String?, thresholdPercent: Int, resetAtMs: Int64?)
  case manualRetryRequired
  case poolReserved
  case adapterUnavailable
  case switchFailed(detail: String)

  var isRecoverableQuota: Bool {
    switch self {
    case .quotaExhausted, .thresholdReached: true
    case .manualRetryRequired, .poolReserved, .adapterUnavailable, .switchFailed: false
    }
  }

  var resetAtMs: Int64? {
    switch self {
    case .quotaExhausted(_, let resetAtMs), .thresholdReached(_, _, let resetAtMs): resetAtMs
    case .manualRetryRequired, .poolReserved, .adapterUnavailable, .switchFailed: nil
    }
  }
}

struct HarnessFallbackExhaustedCandidate: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let reason: HarnessFallbackExhaustedCandidateReason
}

struct HarnessFallbackExhaustedDetail: Equatable, Sendable {
  let earliestRecoveryAtMs: Int64?
  let candidates: [HarnessFallbackExhaustedCandidate]

  init(earliestRecoveryAtMs: Int64?, candidates: [HarnessFallbackExhaustedCandidate]) {
    self.earliestRecoveryAtMs = earliestRecoveryAtMs
    self.candidates = candidates
  }

  init(candidates: [HarnessFallbackExhaustedCandidate]) {
    let resetAts = candidates.filter(\.reason.isRecoverableQuota).compactMap(\.reason.resetAtMs)
    self.init(earliestRecoveryAtMs: resetAts.min(), candidates: candidates)
  }

  var earliestRecoveryAt: Date? {
    earliestRecoveryAtMs.map(Date.init(millisSince1970:))
  }

  var hasRecoverableQuotaCandidate: Bool {
    candidates.contains { $0.reason.isRecoverableQuota }
  }

  var isConsistent: Bool {
    !candidates.isEmpty && (earliestRecoveryAtMs ?? 0) >= 0
      && candidates.allSatisfy { candidate in
        guard candidate.model.map({ !$0.isEmpty }) ?? true else { return false }
        switch candidate.reason {
        case .quotaExhausted(let label, let reset):
          return label?.isEmpty != true && (reset ?? 0) >= 0
        case .thresholdReached(let label, let percent, let reset):
          return label?.isEmpty != true && (1...100).contains(percent) && (reset ?? 0) >= 0
        case .switchFailed(let detail):
          return !detail.isEmpty
        case .manualRetryRequired, .poolReserved, .adapterUnavailable:
          return true
        }
      }
  }
}

struct HarnessFallbackExhaustedEntry: Equatable, Sendable {
  enum Mode: String, Codable, Equatable, Sendable {
    case waitingRecovery
    case stopped
  }

  let mode: Mode
  let detail: HarnessFallbackExhaustedDetail
}

extension HarnessFallbackExhaustedCandidate: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind, model, reason, poolLabel, thresholdPercent, resetAtMs, detail, requiresManualRetry
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    kind = try c.decode(HarnessAgentKind.self, forKey: .kind)
    model = try c.decodeIfPresent(String.self, forKey: .model)
    let poolLabel = try c.decodeIfPresent(String.self, forKey: .poolLabel)
    let resetAtMs = try c.decodeIfPresent(Int64.self, forKey: .resetAtMs)
    switch try c.decode(String.self, forKey: .reason) {
    case "quotaExhausted":
      reason =
        try c.decodeIfPresent(Bool.self, forKey: .requiresManualRetry) == true
        ? .manualRetryRequired : .quotaExhausted(poolLabel: poolLabel, resetAtMs: resetAtMs)
    case "thresholdReached":
      reason = .thresholdReached(
        poolLabel: poolLabel, thresholdPercent: try c.decode(Int.self, forKey: .thresholdPercent),
        resetAtMs: resetAtMs)
    case "poolReserved":
      reason = .poolReserved
    case "adapterUnavailable":
      reason = .adapterUnavailable
    case "switchFailed":
      reason = .switchFailed(detail: try c.decode(String.self, forKey: .detail))
    case let other:
      throw DecodingError.dataCorruptedError(
        forKey: .reason, in: c, debugDescription: "unknown exhausted reason: \(other)")
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(kind, forKey: .kind)
    try c.encodeIfPresent(model, forKey: .model)
    switch reason {
    case .quotaExhausted(let poolLabel, let resetAtMs):
      try c.encode("quotaExhausted", forKey: .reason)
      try c.encodeIfPresent(poolLabel, forKey: .poolLabel)
      try c.encodeIfPresent(resetAtMs, forKey: .resetAtMs)
    case .thresholdReached(let poolLabel, let percent, let resetAtMs):
      try c.encode("thresholdReached", forKey: .reason)
      try c.encodeIfPresent(poolLabel, forKey: .poolLabel)
      try c.encode(percent, forKey: .thresholdPercent)
      try c.encodeIfPresent(resetAtMs, forKey: .resetAtMs)
    case .manualRetryRequired:
      try c.encode("quotaExhausted", forKey: .reason)
      try c.encode(true, forKey: .requiresManualRetry)
    case .poolReserved:
      try c.encode("poolReserved", forKey: .reason)
    case .adapterUnavailable:
      try c.encode("adapterUnavailable", forKey: .reason)
    case .switchFailed(let detail):
      try c.encode("switchFailed", forKey: .reason)
      try c.encode(detail, forKey: .detail)
    }
  }
}

extension HarnessFallbackExhaustedDetail: Codable {
  private enum CodingKeys: String, CodingKey {
    case earliestRecoveryAtMs, candidates
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    earliestRecoveryAtMs = try c.decodeIfPresent(Int64.self, forKey: .earliestRecoveryAtMs)
    candidates = try c.decode([HarnessFallbackExhaustedCandidate].self, forKey: .candidates)
    guard isConsistent else {
      throw DecodingError.dataCorruptedError(
        forKey: .candidates, in: c, debugDescription: "inconsistent fallback-exhausted detail")
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encodeIfPresent(earliestRecoveryAtMs, forKey: .earliestRecoveryAtMs)
    try c.encode(candidates, forKey: .candidates)
  }
}

extension HarnessFallbackExhaustedCandidateReason {
  init?(evaluation: HarnessCandidateEvaluation, threshold: HarnessFallbackThreshold) {
    switch evaluation.unavailability {
    case nil:
      return nil
    case .adapterUnavailable:
      self = .adapterUnavailable
    case .reserved:
      self = .poolReserved
    case .quotaReached(let reached, let isHardLimit, let slot, let recoveryAt, _):
      if evaluation.requiresManualRetry {
        self = .manualRetryRequired
        return
      }
      let pool = reached.first
      let windowLabel = slot.map(HarnessUsagePresentation.windowLabel)
      let label = [pool?.label, windowLabel].compactMap { $0 }.joined(separator: " ")
      let poolLabel = label.isEmpty ? nil : label
      let resetAtMs = recoveryAt.map(\.millisSince1970)
      if isHardLimit || threshold == .limitOnly {
        self = .quotaExhausted(poolLabel: poolLabel, resetAtMs: resetAtMs)
      } else {
        self = .thresholdReached(
          poolLabel: poolLabel, thresholdPercent: threshold.rawValue, resetAtMs: resetAtMs)
      }
    }
  }
}
