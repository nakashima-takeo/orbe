import Foundation

/// 自動引き継ぎ・全候補枯渇・回復待ちの日英辞書（境界線の契機と理由・枯渇ログ・上端バナー）。
extension L10n {
  static let harnessFallbackRecoveryTable: [L10nKey: (ja: String, en: String)] = [
    .harnessSessionStateWaitingRecovery: ("回復待ち", "Waiting for quota"),
    .harnessLivePhaseWaitingRecovery: ("利用枠の回復を待っています", "Waiting for quota"),
    .harnessHandoffTriggerQuota: ("上限切替", "Limit switch"),
    .harnessHandoffTriggerThreshold: ("しきい値切替", "Threshold switch"),
    .harnessHandoffTriggerReserved: ("温存切替", "Reserve switch"),
    .harnessHandoffTriggerAdapter: ("自動切替", "Auto switch"),
    .harnessHandoffCauseQuotaPool: ("%1$@ の %2$@ 枠上限", "the %1$@ %2$@ limit"),
    .harnessHandoffCauseQuota: ("%@ の利用枠上限", "the %@ usage limit"),
    .harnessHandoffCauseThresholdPool: (
      "%1$@ の %2$@ 枠のしきい値 %3$lld%%", "the %1$@ %2$@ threshold of %3$lld%%"
    ),
    .harnessHandoffCauseThreshold: (
      "%1$@ の利用枠のしきい値 %2$lld%%", "the %1$@ usage threshold of %2$lld%%"
    ),
    .harnessHandoffCauseReserved: ("%@ の枠の温存", "the reserved %@ pool"),
    .harnessHandoffCauseAdapter: ("%@ のアダプタ不可", "the unavailable %@ adapter"),
    .harnessHandoffCauseRecovery: ("（回復 %@）", " (resets in %@)"),
    .harnessHandoffTailRoot: ("%@により自動引き継ぎ", "Handed off automatically due to %@"),
    .harnessHandoffTailChildRole: (
      "%1$@により、役割 %2$@ の第 %3$lld 候補へ引き継ぎ", "Handed off to candidate %3$lld of role %2$@ due to %1$@"
    ),
    .harnessHandoffTailChild: (
      "%1$@により、第 %2$lld 候補へ引き継ぎ", "Handed off to candidate %2$lld due to %1$@"
    ),
    .harnessHandoffTailRecovered: ("%@による回復待ちから再開", "Resumed after waiting out %@"),
    .harnessLogVerbWaiting: ("待機", "Waiting"),
    .harnessLogVerbWaited: ("待機済", "Waited"),
    .harnessLogVerbStopped: ("停止", "Stopped"),
    .harnessLogFallbackExhaustedMain: ("利用可能なフォールバック候補がありません", "No fallback candidates available"),
    .harnessLogNoteEarliestRecovery: ("最短 %@", "earliest %@"),
    .harnessExhaustedReasonQuotaPool: ("%@ 上限", "%@ limit"),
    .harnessExhaustedReasonQuota: ("上限到達", "Limit reached"),
    .harnessExhaustedReasonThresholdPool: ("%1$@ %2$@%% 到達", "%1$@ at %2$@%%"),
    .harnessExhaustedReasonThreshold: ("%lld%% 到達", "At %lld%%"),
    .harnessExhaustedReasonReserved: ("温存中", "Reserved"),
    .harnessExhaustedReasonAdapter: ("アダプタ不可", "Adapter unavailable"),
    .harnessExhaustedReasonSwitchFailed: ("切替失敗（%@）", "Switch failed (%@)"),
    .harnessExhaustedRemaining: ("（%@）", " (%@)"),
    .harnessBannerRecoveryWaitRoot: ("利用枠の回復を待っています", "Waiting for quota to recover"),
    .harnessBannerRecoveryWaitChild: (
      "子セッション %@ が利用枠の回復を待っています", "Child session %@ is waiting for quota to recover"
    ),
    .harnessBannerRecoveryWaitChildRole: (
      "子セッション %1$@（%2$@）が利用枠の回復を待っています", "Child session %1$@ (%2$@) is waiting for quota to recover"
    ),
    .harnessBannerRecoveryWaitSelf: ("%@ は利用枠の回復を待っています", "%@ is waiting for quota to recover"),
    .harnessBannerRecoveryWaitSelfRole: (
      "%1$@（%2$@）は利用枠の回復を待っています", "%1$@ (%2$@) is waiting for quota to recover"
    ),
    .harnessBannerRecoveryAutoResume: ("（最短 %@・回復後に自動再開）", " (earliest %@; resumes automatically)"),
    .harnessBannerRecoveryAutoResumeUnknown: ("（回復後に自動再開）", " (resumes automatically)"),
    .harnessBannerRecoveryEarliest: ("（最短 %@）", " (earliest %@)"),
    .harnessBannerRecoverySoon: ("（まもなく再確認）", " (checking again shortly)"),
    .harnessBannerRecoveryOthers: ("（ほか %lld 件）", " (+%lld more)"),
    .harnessBannerExhaustedStop: (
      "すべての候補が温存中または利用不可のため停止しました", "Stopped because every candidate is reserved or unavailable"
    ),
    .harnessBannerPinnedStop: (
      "指定したモデルが温存中または利用不可のため停止しました",
      "Stopped because the specified model is reserved or unavailable"
    ),
    .harnessBannerExhaustedStopDismissHelp: ("停止の通知を閉じる", "Dismiss the stop notice"),
    .harnessActionStopConversation: ("停止", "Stop"),
    .harnessActionOpenNamedSession: ("%@ を開く", "Open %@"),
  ]
}
