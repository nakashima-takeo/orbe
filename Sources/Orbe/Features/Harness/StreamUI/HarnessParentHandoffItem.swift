import Foundation

/// 親ハンドオフで引き継いだ、続きを開ける子セッション。
struct HarnessParentHandoffChildItem: Identifiable, Equatable, Sendable {
  let id: String
  /// 役割なしの子は `nil`。
  let role: String?
  let modelPair: HarnessModelPairParts
  /// 会話内に残っていて開けるか。
  let canOpen: Bool
}

/// セッション内ハンドオフの境界線（`<旧モデル (CLI)> → <新モデル (CLI)>`）と引き継ぎ要約。表示文字列は無害化済み。
struct HarnessParentHandoffItem: Identifiable, Equatable, Sendable {
  let id: String
  let fromPair: HarnessModelPairParts
  let toPair: HarnessModelPairParts
  /// 自動引き継ぎの理由（手動の切替は `nil`）。
  let reason: HarnessHandoffReasonItem?
  let recentTurnCount: Int
  let changedFiles: [HarnessHandoffChangedFile]
  let totalChangedFileCount: Int
  let resumableChildren: [HarnessParentHandoffChildItem]
  let totalResumableChildCount: Int
  /// 新しい CLI への接続時に送信しなかった外部 MCP サーバー。
  let excludedMCPServers: [HarnessExcludedMCPServer]
}

/// 自動引き継ぎの契機と理由（境界線の契機ラベルと展開時の理由行）。残り時間は描画時刻から求める。
struct HarnessHandoffReasonItem: Equatable, Sendable {
  let trigger: HarnessHandoffTrigger
  let fromKind: HarnessAgentKind
  let poolLabel: String?
  let thresholdPercent: Int?
  let resetAt: Date?
  let recoveredFromWait: Bool
  let candidateRank: Int?
  /// 子セッションの境界か（親は `false`）。
  let isChild: Bool
  /// 子セッションの役割（役割なしの子・親は `nil`）。
  let role: String?

  /// 境界線のピルに添える契機ラベル。
  var labelKey: L10nKey {
    recoveredFromWait ? .harnessHandoffTriggerRecovered : trigger.labelKey
  }

  /// 展開時の理由行（例: `claude の 5h 枠上限（回復 42m）により自動引き継ぎ`）。
  func text(now: Date, localization: LocalizationStore) -> String {
    var cause = causeText(localization)
    if let remaining = HarnessUsagePresentation.formatResetRemaining(resetsAt: resetAt, now: now) {
      cause += localization.format(.harnessHandoffCauseRecovery, remaining)
    }
    if recoveredFromWait { return localization.format(.harnessHandoffTailRecovered, cause) }
    guard isChild, let rank = candidateRank else {
      return localization.format(.harnessHandoffTailRoot, cause)
    }
    if let role { return localization.format(.harnessHandoffTailChildRole, cause, role, rank) }
    return localization.format(.harnessHandoffTailChild, cause, rank)
  }

  private func causeText(_ localization: LocalizationStore) -> String {
    let cli = fromKind.rawValue
    switch trigger {
    case .thresholdReached:
      if let percent = thresholdPercent {
        if let poolLabel {
          return localization.format(.harnessHandoffCauseThresholdPool, cli, poolLabel, percent)
        }
        return localization.format(.harnessHandoffCauseThreshold, cli, percent)
      }
    case .poolReserved:
      return localization.format(.harnessHandoffCauseReserved, cli)
    case .adapterUnavailable:
      return localization.format(.harnessHandoffCauseAdapter, cli)
    case .manual, .quotaExhausted:
      break
    }
    if let poolLabel { return localization.format(.harnessHandoffCauseQuotaPool, cli, poolLabel) }
    return localization.format(.harnessHandoffCauseQuota, cli)
  }
}

extension HarnessHandoffTrigger {
  /// 自動切替の契機ラベル（境界線のピル・同一 CLI のモデル切替ログの注記）。
  var labelKey: L10nKey {
    switch self {
    case .manual, .quotaExhausted: .harnessHandoffTriggerQuota
    case .thresholdReached: .harnessHandoffTriggerThreshold
    case .poolReserved: .harnessHandoffTriggerReserved
    case .adapterUnavailable: .harnessHandoffTriggerAdapter
    }
  }
}
