import Foundation

extension L10n {
  static let attentionTable: [L10nKey: (ja: String, en: String)] = [
    .attentionHintJump: ("そのタブへ移動", "Jump to tab"),
    .attentionHintSelect: ("選択", "Select"),
    .attentionHintClose: ("閉じる", "Close"),
    .attentionHintJobs: ("ジョブの一覧へ", "Show jobs"),
    .attentionHintAnswer: ("会話を開いて答える", "Open and answer"),
    .attentionHintAskAI: ("AI に聞く", "Ask AI"),
    .attentionHintBack: ("戻る", "Back"),
    .attentionEmpty: ("対応するものはありません", "Nothing needs your attention"),
    .attentionTurnFailed: ("ターンが失敗しました", "Turn failed"),
    .attentionWorkspaceOnMac: ("%@（%@）", "%@ (%@)"),
    .jobsTitle: ("ジョブ", "Jobs"),
    .jobStateHeld: ("保留中", "On hold"),
    .jobStateRunning: ("動作中", "Running"),
    .jobStateIdle: ("待機中", "Idle"),
    .jobStateDisabled: ("無効", "Disabled"),
    .jobTimeRunning: ("%@ 経過", "%@ elapsed"),
    .jobTimeNextStart: ("次回 %@", "Next %@"),
    .jobTimeLastEnd: ("前回 %@ 前", "Last %@ ago"),
    .jobTimeNeverRun: ("未実行", "Never run"),
    .jobDraftProblem: (
      "ジョブ「%@」（ID: %@）が「%@」になっています。原因を調べて、直し方を教えてください。",
      "The job \"%@\" (ID: %@) is in the state \"%@\". Find the cause and tell me how to fix it."
    ),
    .jobDraftStatus: (
      "ジョブ「%@」（ID: %@）の状態と、最近の実行の結果を教えてください。",
      "Tell me the status of the job \"%@\" (ID: %@) and the results of its recent runs."
    ),
    .menubarWorkingSummary: ("%lld 実行中 — %@", "%lld working — %@"),
    .menubarClickToTab: ("クリックでそのタブへ", "Click to jump to the tab"),
    .menubarOpenOrbe: ("orbe を開く", "Open orbe"),
    .menubarPermissionHint: (
      "背面からの ⌘⌘ はアクセシビリティ許可で使えます — クリックで設定へ",
      "⌘⌘ from the background needs Accessibility permission — click to open settings"
    ),
    .menubarJobWaiting: ("確認待ち", "Waiting"),
    .menubarJobFailed: ("失敗", "Failed"),
    .menubarJobDone: ("完了", "Done"),
    .menubarJobStopped: ("起動停止", "Stopped"),
    .menubarJobCheckFailed: ("監視失敗", "Watch failed"),
    .menubarJobConditionError: ("条件の誤り", "Bad condition"),
    .menubarJobOthers: ("ほか %lld 件", "+%lld more"),
    .settingsGlobalCmdTapLabel: ("グローバル ⌘⌘（メニューバー）", "Global ⌘⌘ (menu bar)"),
    .settingsGlobalCmdTapGranted: ("有効", "Enabled"),
    .settingsGlobalCmdTapDenied: (
      "未許可 — ↵ でシステム設定を開く", "Off — ↵ System Settings"
    ),
    .settingsGlobalCmdTapRestartNote: (
      "未反映時は「すべて終了」後に再起動", "If no effect, “Quit All”"
    ),
  ]
}
