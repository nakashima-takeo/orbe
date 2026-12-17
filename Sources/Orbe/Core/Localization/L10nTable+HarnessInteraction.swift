import Foundation

/// ハーネスの確認カード、浮遊コンポーザーカード（入力欄・ツールバー・ライブキャップ）、`/` 補完、`model`/`sessions` パレットの文言分冊。
extension L10n {
  static let harnessInteractionTable: [L10nKey: (ja: String, en: String)] = [
    .harnessInquiryDefaultTitle: ("確認", "Confirmation"),
    .harnessInquiryOpenSourceHelp: ("%@ のセッションを開く", "Open the %@ session"),
    .harnessInquiryBackgroundWorking: ("%@ 稼働中", "%@ running"),
    .harnessInquiryBackgroundWorkingMore: ("%@ ほか %lld 稼働中", "%@ and %lld more running"),
    .harnessInquiryOtherLabel: ("その他（自由入力）", "Other (custom input)"),
    .harnessInquiryOtherPlaceholder: ("回答を入力…", "Enter response…"),
    .harnessInquiryHintSingle: (
      "↑↓ / 1-9 選択 · ↵ 確定 · Esc 入力欄",
      "↑↓ / 1-9 Select · ↵ Confirm · Esc Input"
    ),
    .harnessInquiryHintMulti: (
      "↑↓ 移動 · Space 切替 · ↵ 確定 · Esc 入力欄",
      "↑↓ Move · Space Toggle · ↵ Confirm · Esc Input"
    ),
    .harnessInquiryHintTabCycle: ("Tab 切替", "Tab Switch"),
    .harnessInquiryNext: ("次へ", "Next"),
    .harnessInquirySubmit: ("回答", "Submit"),
    .harnessInquiryTruncatedContent: (
      "表示上限を超えたため一部の内容を省略しました。",
      "Some content was omitted due to the display limit."
    ),
    .harnessInquiryShowRawInput: ("引数 JSON を表示", "Show arguments JSON"),
    .harnessInquiryHideRawInput: ("引数 JSON を隠す", "Hide arguments JSON"),
    .harnessInquiryNoPermissionOptions: (
      "応答可能な選択肢がありません。下の停止ボタンから会話を中断できます。",
      "No response options are available. You can interrupt the conversation using the stop button below."
    ),
    .harnessInquiryElevateToNever: (
      "この会話は確認なしで続ける",
      "Continue this conversation without confirmation"
    ),
    .harnessInquiryCounter: ("%lld / %lld", "%lld / %lld"),
    .harnessInquiryPreviousLabel: ("前の問い合わせ", "Previous inquiry"),
    .harnessInquiryNextLabel: ("次の問い合わせ", "Next inquiry"),
    .harnessComposerPlaceholderLive: (
      "続けて指示を入力…（/ でスキル補完）",
      "Continue with instructions… (/ for skills)"
    ),
    .harnessComposerPlaceholderQueued: (
      "次の指示を予約入力…",
      "Queue the next instruction…"
    ),
    .harnessComposerPlaceholderOffline: (
      "接続後に入力できます",
      "Available after connecting"
    ),
    .harnessComposerQueuedHeader: ("予約 %lld", "Queued %lld"),
    .harnessComposerQueuedMore: ("ほか %lld 件", "+%lld more"),
    .harnessComposerStop: ("停止", "Stop"),
    .harnessComposerStopHelp: ("会話を中断します（Esc×2）", "Interrupt the conversation (Esc×2)"),
    .harnessComposerSendHelp: ("送信（Enter）", "Send (Enter)"),
    .harnessComposerExpandInput: ("予約入力", "Queue input"),
    .harnessComposerCollapseInput: ("入力を閉じる", "Close input"),
    .harnessComposerExpandInputHelp: (
      "確認待ちの間に次の指示を予約入力します（Tab）",
      "Queue the next instruction while waiting for confirmation (Tab)"
    ),
    .harnessComposerDraftRetained: ("入力中の下書きがあります", "A draft is retained"),
    .harnessLivePhaseConnecting: ("接続中", "Connecting"),
    .harnessLivePhaseWaitingResponse: ("応答待ち", "Waiting for response"),
    .harnessLivePhaseThinking: ("思考中", "Thinking"),
    .harnessLivePhaseRunningTool: ("ツール実行中", "Running tool"),
    .harnessLivePhaseStreaming: ("生成中", "Generating"),
    .harnessLivePhaseWaitingChildren: ("子エージェント待機中", "Waiting on subagents"),
    .harnessLivePhaseBackgroundWorking: ("他セッション稼働中", "Other sessions running"),
    .harnessLiveDetailConnecting: ("エージェントへ接続しています…", "Connecting to the agent…"),
    .harnessLiveDetailWaitingResponse: ("応答を待っています…", "Waiting for a response…"),
    .harnessLiveDetailThinking: ("考えています…", "Thinking…"),
    .harnessLiveDetailRunningTool: ("ツールを実行しています…", "Running a tool…"),
    .harnessLiveDetailStreaming: ("回答を生成しています…", "Generating the response…"),
    .harnessLiveDetailWaitingChildren: (
      "子エージェントの報告を待っています…",
      "Waiting for subagent reports…"
    ),
    .harnessComposerInterruptArmHint: (
      "もう一度 Esc で中断",
      "Press Esc again to interrupt"
    ),
    .harnessSlashCommandLayer: ("コマンド", "Command"),
    .harnessSlashModelDesc: (
      "親セッションのモデルを切り替える",
      "Switch the parent session model"
    ),
    .harnessStatusModelSwitching: ("切替中…", "Switching…"),
    .harnessStatusModelUnset: ("既定", "Default"),
    .harnessStatusSessionCount: ("%lld セッション", "%lld sessions"),
    .harnessStatusApprovalNextTurn: ("%@ · 次ターン反映", "%@ · Next turn"),
    .harnessStatusApprovalNextTurnHelp: (
      "進行中のターンは確認なしのまま継続しています。即座に止めるには中断してください。",
      "An active turn is still running without confirmation. Stop the conversation to interrupt immediately."
    ),
    .harnessModelPalettePlaceholder: ("モデルを絞り込み", "Filter models"),
    .harnessModelPaletteHintSwitch: ("切替", "Switch"),
    .harnessModelPaletteHintSelect: ("選択", "Select"),
    .harnessModelPaletteHintClose: ("閉じる", "Close"),
    .harnessModelPaletteEmpty: (
      "選択可能なモデル候補がありません。",
      "No model options available."
    ),
    .harnessModelPaletteNoMatch: (
      "一致するモデルがありません。",
      "No matching models."
    ),
    .harnessModelPaletteErrorFallback: (
      "モデルの切り替えに失敗しました。",
      "Failed to switch the model."
    ),
    .harnessModelBlockerClosing: (
      "会話が終了処理中のためモデルを切り替えられません。",
      "Cannot switch models while the conversation is closing."
    ),
    .harnessModelBlockerSwitching: (
      "モデルを切り替えています…",
      "Switching model…"
    ),
    .harnessModelBlockerApprovalSwitching: (
      "承認ポリシーを切り替えています…",
      "Switching approval policy…"
    ),
    .harnessModelBlockerNotReady: (
      "親セッションが接続完了状態ではないためモデルを切り替えられません。",
      "Cannot switch models while the parent session is not ready."
    ),
    .harnessModelBlockerTurnActive: (
      "ターン進行中または開始待ち中のためモデルを切り替えられません。",
      "Cannot switch models while a turn is active or queued."
    ),
    .harnessSessionsPaletteHintOpen: ("表示", "View"),
    .harnessSessionsPaletteHintSelect: ("選択", "Select"),
    .harnessSessionsPaletteHintClose: ("閉じる", "Close"),
    .harnessSessionsPaletteEmpty: ("セッションはありません。", "No sessions."),
    .harnessSessionRunning: ("稼働", "Active"),
    .harnessSessionSuspended: ("休止", "Suspended"),
    .harnessSessionCurrentTag: ("閲覧中", "Viewing"),
    .harnessSessionWaitingBadge: ("待ち %lld", "%lld waiting"),
    .harnessApprovalPaletteBreadcrumb: ("承認ポリシー", "Approval Policy"),
    .harnessApprovalPaletteNextTurnNotice: (
      "「確認あり」「自動判定」への変更は次ターンから反映されます（「確認なし」は即時自動承認されます。進行中のターンを止めるには中断してください）。",
      "Changes to Ask or Auto take effect on the next turn "
        + "(Never auto-approves immediately; interrupt to stop active turns)."
    ),
    .harnessApprovalPaletteErrorFallback: (
      "承認ポリシーの切り替えに失敗しました。",
      "Failed to switch the approval policy."
    ),
    .harnessApprovalBlockerClosing: (
      "会話が終了処理中のため承認ポリシーを切り替えられません。",
      "Cannot switch approval policy while the conversation is closing."
    ),
    .harnessApprovalBlockerSwitching: (
      "承認ポリシーを切り替えています…",
      "Switching approval policy…"
    ),
    .harnessApprovalBlockerModelSwitching: (
      "モデル切替の実行中は承認ポリシーを切り替えられません。",
      "Cannot switch approval policy while switching models."
    ),
    .harnessApprovalBlockerNotReady: (
      "親セッションが接続完了状態ではないため承認ポリシーを切り替えられません。",
      "Cannot switch approval policy while the parent session is not ready."
    ),
  ]
}
