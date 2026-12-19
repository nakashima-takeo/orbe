import Foundation

/// 配信済み（`.delivered` 追記済み）の未完ターン。未配信（次ターン前・休止子の再開前）の元配信は受信箱に置いたままにし、
/// 本型を作らない。
struct ActiveTurnBudget: Equatable {
  let originalDeliveries: [HarnessDelivery]
  /// ターン開始時点の確定件数（`.delivered` の位置）。
  let turnStartCommittedCount: Int
  let startedAt: Date
  let startedUptime: TimeInterval
  /// ツールの実行・ハーネスツールの受理・空白以外の応答のいずれかが確定した（一度立てば同ターン中は戻さない）。
  var hasProgress: Bool
}

/// 1 待機サイクル（1 論理ターン）の試行記録。優先順リストを最大 1 周までに抑える。
struct FallbackCycleLedger: Equatable {
  var triedCandidates: Set<HarnessFallbackCandidate> = []
  /// CLI 標準モデル（モデル未指定）で試した CLI。
  var triedDefaultKinds: Set<HarnessAgentKind> = []
  /// ターン中の上限到達を受けた候補（評価器へ反映されていなくても回復待ちの対象にする）。
  var runtimeExceededCandidates: Set<HarnessFallbackCandidate> = []
  var runtimeExceededKinds: Set<HarnessAgentKind> = []
  /// 評価器では使えるのに切り替えられなかった候補と理由。
  var switchFailuresByCandidate: [HarnessFallbackCandidate: String] = [:]

  func hasTried(_ candidate: HarnessFallbackCandidate) -> Bool {
    triedCandidates.contains(candidate)
  }

  mutating func markTried(kind: HarnessAgentKind, model: String?) {
    if let model {
      triedCandidates.insert(HarnessFallbackCandidate(kind: kind, model: model))
    } else {
      triedDefaultKinds.insert(kind)
    }
  }

  mutating func markRuntimeExceeded(kind: HarnessAgentKind, model: String?) {
    markTried(kind: kind, model: model)
    if let model {
      runtimeExceededCandidates.insert(HarnessFallbackCandidate(kind: kind, model: model))
    } else {
      runtimeExceededKinds.insert(kind)
    }
  }

  func isRuntimeExceeded(_ candidate: HarnessFallbackCandidate) -> Bool {
    runtimeExceededCandidates.contains(candidate) || runtimeExceededKinds.contains(candidate.kind)
  }
}

/// 回復待ちの再確認の契機。
enum RecoveryProbeTrigger: Equatable, Sendable {
  case timer
  case policyChange(HarnessFallbackPolicyChangeReason)
}

/// 回復待ちの再確認の間隔。
struct HarnessRecoveryTiming: Equatable, Sendable {
  /// 最短の解除時刻からこの秒数だけ遅らせて確認する。
  var resetBufferSeconds: TimeInterval = 5
  /// 解除時刻の分からない候補があるときの確認間隔の上限。
  var unknownResetInterval: TimeInterval = 300
  /// 未回復だったときの再確認間隔（以降は最後の値を繰り返す）。
  var backoffIntervals: [TimeInterval] = [60, 180, 300]
  /// 未接続の `claude` の実回復の裏取り（`quota/status`）の時間切れ。
  var claudeQuotaVerifyTimeout: TimeInterval = 8

  static let `default` = HarnessRecoveryTiming()

  /// 次に再確認する時刻。`recoveryDates` は待機対象（上限・しきい値到達）候補ごとの解除時刻（不明は `nil`）。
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

/// 壁時計の 1 ショットタイマー。発火時刻と処理を受け取り、取消口を返す。
typealias HarnessRecoveryTimerScheduler =
  @MainActor (_ fireAt: Date, _ onFire: @escaping @MainActor () -> Void) -> @MainActor () -> Void

/// 自動引き継ぎの契機と理由メタ（境界ログ・モデル切替ログに記録する）。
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

/// セッションの回復待ち（メモリ上のみ。アプリ再起動後は再開しない）。
struct HarnessSessionRecoveryWait {
  /// 待機を作るたびに進む世代（`await` から戻るたびに一致を確かめる）。
  let generation: UInt64
  /// 配信済みの未完ターン（未配信なら `nil`。元配信は受信箱に残る）。
  let inProgressTurn: ActiveTurnBudget?
  let reason: HarnessAutoFallbackReason
  var detail: HarnessFallbackExhaustedDetail
  var nextProbeAt: Date
  var backoffStep = 0
  /// 待機入り・直近の再確認の時点の優先順と候補ごとの利用可否（即時再判定は、ここから使えるようになった候補だけで起こす）。
  var baselineChain: [HarnessFallbackCandidate]
  var baselineUsable: [HarnessFallbackCandidate: Bool]
  /// 評価器では使えるのに切り替えられなかった候補（次のタイマー確認まで即時再判定の対象にしない）。
  var excludedUntilTimer: Set<HarnessFallbackCandidate>
  var pendingProbe: RecoveryProbeTrigger?
  var isProbing = false
  /// 親の手動モデル選択の実行中（タイマーを止め、待機データは保持する）。
  var isPausedForManualSwitch = false
  /// 再確認中に届いた変更（利用量以外）。終わってから 1 回だけ評価し直す。
  var deferredPolicyChange: HarnessFallbackPolicyChangeReason?
  var cancelTimer: (@MainActor () -> Void)?
  var activeProbeCanceller: (@MainActor () -> Void)?

  var earliestRecoveryAt: Date? { detail.earliestRecoveryAt }
}

/// 回復待ちの表示用の写し（スナップショット・バナー用）。
struct HarnessRecoveryWaitSnapshot: Equatable, Sendable {
  let earliestRecoveryAt: Date?
  let isDelivered: Bool
}

/// 配信済みターンの上限到達を受けた自動引き継ぎの結果。
enum HarnessTurnQuotaHandling {
  /// 切り替えた。同じ論理ターンをこのプロンプトで続ける。
  case continuePrompt(String)
  /// 回復待ちへ入った（ターンは結果を記録せずに止める）。
  case suspended
  /// この結果でターンを終える（全候補枯渇の即停止・中断）。
  case finish(HarnessTurnResult)
  /// 自動引き継ぎの対象外（明示指定の子・優先順が空・判定材料なし）。
  case notApplicable
}

/// 次ターン前・休止子の再開前の事前評価の結果。
enum HarnessPreTurnFallbackOutcome {
  /// 現在の CLI・モデルのまま進める。
  case proceed
  /// 切替・回復待ち・失敗確定のいずれかを済ませた（ループで状態を見直す）。
  case handled
}
