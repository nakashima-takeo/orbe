import Foundation

/// 全候補枯渇時に 1 候補が使えなかった理由（日英ロケールに依らない構造で保存し、表示時に整形する）。
enum HarnessFallbackExhaustedCandidateReason: Equatable, Sendable {
  case quotaExhausted(poolLabel: String?, resetAtMs: Int64?)
  case thresholdReached(poolLabel: String?, thresholdPercent: Int, resetAtMs: Int64?)
  case poolReserved
  case adapterUnavailable
  case switchFailed(detail: String)

  /// 回復を待てば使えるようになる（上限・しきい値到達）。
  var isRecoverableQuota: Bool {
    switch self {
    case .quotaExhausted, .thresholdReached: true
    case .poolReserved, .adapterUnavailable, .switchFailed: false
    }
  }

  var resetAtMs: Int64? {
    switch self {
    case .quotaExhausted(_, let resetAtMs), .thresholdReached(_, _, let resetAtMs): resetAtMs
    case .poolReserved, .adapterUnavailable, .switchFailed: nil
    }
  }
}

struct HarnessFallbackExhaustedCandidate: Equatable, Sendable {
  let kind: HarnessAgentKind
  /// `nil` は CLI 標準のモデル（モデルを報告しない CLI で、モデルを指定せずに起動した子）。
  let model: String?
  let reason: HarnessFallbackExhaustedCandidateReason
}

/// 優先順の全候補が使えなかったときの試行結果（最短回復時刻と候補ごとの理由）。
struct HarnessFallbackExhaustedDetail: Equatable, Sendable {
  let earliestRecoveryAtMs: Int64?
  let candidates: [HarnessFallbackExhaustedCandidate]

  init(earliestRecoveryAtMs: Int64?, candidates: [HarnessFallbackExhaustedCandidate]) {
    self.earliestRecoveryAtMs = earliestRecoveryAtMs
    self.candidates = candidates
  }

  /// 最短回復時刻を、回復を待てば使える候補の解除時刻から求める。
  init(candidates: [HarnessFallbackExhaustedCandidate]) {
    let resetAts = candidates.filter(\.reason.isRecoverableQuota).compactMap(\.reason.resetAtMs)
    self.init(earliestRecoveryAtMs: resetAts.min(), candidates: candidates)
  }

  var earliestRecoveryAt: Date? {
    earliestRecoveryAtMs.map(HarnessConversationPersistence.date)
  }

  /// 回復を待てば使える候補が 1 件以上ある。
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
        case .poolReserved, .adapterUnavailable:
          return true
        }
      }
  }
}

/// 全候補枯渇ログ（`entry_type = "fallback-exhausted"`）。回復待ちへの移行と、未配信時の即停止で記録する。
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
    case kind, model, reason, poolLabel, thresholdPercent, resetAtMs, detail
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    kind = try c.decode(HarnessAgentKind.self, forKey: .kind)
    model = try c.decodeIfPresent(String.self, forKey: .model)
    let poolLabel = try c.decodeIfPresent(String.self, forKey: .poolLabel)
    let resetAtMs = try c.decodeIfPresent(Int64.self, forKey: .resetAtMs)
    switch try c.decode(String.self, forKey: .reason) {
    case "quotaExhausted":
      reason = .quotaExhausted(poolLabel: poolLabel, resetAtMs: resetAtMs)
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
  /// 評価器の結果から、保存用の理由を作る（定額枠の範囲で使える候補は `nil`）。
  init?(evaluation: HarnessCandidateEvaluation, threshold: HarnessFallbackThreshold) {
    switch evaluation.unavailability {
    case nil:
      return nil
    case .adapterUnavailable:
      self = .adapterUnavailable
    case .reserved:
      self = .poolReserved
    case .quotaReached(let reached, let isHardLimit, let slot, let recoveryAt, _):
      let pool = reached.first
      let windowLabel = slot.map(HarnessUsagePresentation.windowLabel)
      let label = [pool?.label, windowLabel].compactMap { $0 }.joined(separator: " ")
      let poolLabel = label.isEmpty ? nil : label
      let resetAtMs = recoveryAt.map(HarnessConversationPersistence.millis)
      if isHardLimit || threshold == .limitOnly {
        self = .quotaExhausted(poolLabel: poolLabel, resetAtMs: resetAtMs)
      } else {
        self = .thresholdReached(
          poolLabel: poolLabel, thresholdPercent: threshold.rawValue, resetAtMs: resetAtMs)
      }
    }
  }
}
