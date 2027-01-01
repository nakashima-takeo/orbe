import Foundation

extension L10n {
  static let harnessInteractionTable: [L10nKey: (ja: String, en: String)] = [
    .harnessInquiryDefaultTitle: ("確認", "Confirmation"),
    .harnessInquiryOpenSourceHelp: ("%@ のセッションを開く", "Open the %@ session"),
    .harnessInquiryMoreCount: ("ほか %lld 件", "%lld more"),
    .harnessInquiryOtherLabel: ("その他（自由入力）", "Other (custom input)"),
    .harnessInquiryOtherPlaceholder: ("回答を入力…", "Enter response…"),
    .harnessInquiryInterrupt: ("中断", "Interrupt"),
    .harnessInquiryBack: ("戻る", "Back"),
    .harnessInquiryNext: ("次へ", "Next"),
    .harnessInquirySubmit: ("回答を送信", "Submit"),
    .harnessInquiryTruncatedContent: (
      "表示上限を超えたため一部の内容を省略しました。",
      "Some content was omitted due to the display limit."
    ),
    .harnessInquiryShowRawInput: ("JSON", "JSON"),
    .harnessInquiryHideRawInput: ("JSON を隠す", "Hide JSON"),
    .harnessInquiryNoPermissionOptions: (
      "応答可能な選択肢がありません。会話を中断できます。",
      "No response options are available. You can interrupt the conversation."
    ),
    .harnessInquiryElevateToNever: ("以降すべて自動許可", "Auto-approve all"),
    .harnessInquiryElevateToNeverHelp: (
      "この会話の承認ポリシーを Allow all に変更します",
      "Switch this conversation's approval policy to Allow all"
    ),
    .harnessPermissionHeadingEditAndExecute: (
      "ファイル編集とコマンド実行を許可しますか",
      "Allow editing files and running a command?"
    ),
    .harnessPermissionHeadingEdit: (
      "ファイルの編集を許可しますか",
      "Allow editing files?"
    ),
    .harnessPermissionHeadingExecute: (
      "コマンドの実行を許可しますか",
      "Allow running this command?"
    ),
    .harnessPermissionHeadingDelete: (
      "ファイルの削除を許可しますか",
      "Allow deleting files?"
    ),
    .harnessPermissionHeadingMove: (
      "ファイルの移動を許可しますか",
      "Allow moving files?"
    ),
    .harnessPermissionHeadingRead: (
      "ファイルの読み取りを許可しますか",
      "Allow reading files?"
    ),
    .harnessPermissionHeadingSearch: (
      "検索の実行を許可しますか",
      "Allow searching?"
    ),
    .harnessPermissionHeadingFetch: (
      "外部データの取得を許可しますか",
      "Allow fetching external data?"
    ),
    .harnessPermissionHeadingGeneric: (
      "操作の実行を許可しますか",
      "Allow this action?"
    ),
    .harnessTrustPromptTitleRepo: (
      "このリポジトリを信頼しますか",
      "Trust this repository?"
    ),
    .harnessTrustPromptTitleFolder: (
      "このフォルダを信頼しますか",
      "Trust this folder?"
    ),
    .harnessTrustPromptBodyRepo: (
      "信頼すると、このリポジトリに書かれたフックや MCP サーバーのコマンドが、確認なしで動きます。\n"
        + "次からは確認しません。",
      "If you trust it, commands in the hooks and MCP servers defined in this repository run "
        + "without asking.\nOrbe will not ask again."
    ),
    .harnessTrustPromptBodyFolder: (
      "信頼すると、このフォルダに書かれたフックや MCP サーバーのコマンドが、確認なしで動きます。\n"
        + "次からは確認しません。",
      "If you trust it, commands in the hooks and MCP servers defined in this folder run "
        + "without asking.\nOrbe will not ask again."
    ),
    .harnessTrustPromptTrustAndSend: (
      "信頼して送信",
      "Trust and Send"
    ),
    .harnessTrustPromptTrustAndResume: (
      "信頼して再開",
      "Trust and Resume"
    ),
    .harnessTrustPromptDecline: (
      "信頼しない",
      "Don't Trust"
    ),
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
    .harnessComposerPlaceholderSubagent: (
      "メイン会話へ送信…",
      "Send to main conversation…"
    ),
    .harnessComposerPlaceholderDraft: (
      "指示を入力…（/ でスキル補完）",
      "Enter instructions… (/ for skills)"
    ),
    .harnessComposerPlaceholderConnecting: ("接続しています…", "Connecting…"),
    .harnessDraftHeading: ("新しい会話", "New conversation"),
    .harnessDraftNoAdapterLabel: ("アダプタ未導入", "No adapter"),
    .harnessComposerQueuedHeader: ("予約 %lld", "Queued %lld"),
    .harnessComposerQueuedMore: ("ほか %lld 件", "+%lld more"),
    .harnessComposerSendNow: ("今すぐ送る", "Send now"),
    .harnessComposerStop: ("停止", "Stop"),
    .harnessComposerStopHelp: ("会話を中断します（Esc×2）", "Interrupt the conversation (Esc×2)"),
    .harnessComposerSendHelp: ("送信（Enter）", "Send (Enter)"),
    .harnessLivePhaseConnecting: ("接続中", "Connecting"),
    .harnessLivePhaseWaitingResponse: ("応答を待っています", "Waiting for response"),
    .harnessLivePhaseThinking: ("思考中", "Thinking"),
    .harnessLivePhaseRunningTool: ("ツール実行中", "Running tool"),
    .harnessLivePhaseStreaming: ("回答を生成中", "Generating response"),
    .harnessLivePhaseWaitingChildren: ("サブエージェントを実行中", "Running subagents"),
    .harnessLivePhaseBackgroundWorking: ("別セッション稼働中", "Other session running"),
    .harnessLiveJumpLatest: ("最新へ", "Latest"),
    .harnessLiveJumpSession: ("%@へ", "Go to %@"),
    .harnessComposerInterruptArmHint: (
      "もう一度 Esc で中断",
      "Press Esc again to interrupt"
    ),
    .harnessComposerRewindArmHint: (
      "もう一度 Esc で巻き戻し",
      "Press Esc again to rewind"
    ),
    .harnessRewindSelecting: ("%lld つ前に戻しています", "Rewinding by %lld"),
    .harnessRewindSelectingNote: ("送ると確定します", "Takes effect when you send"),
    .harnessRewindUnavailable: ("ここへは戻せません", "Can't rewind to here"),
    .harnessRewindUnavailableNote: ("位置の記録がありません", "No recorded position"),
    .harnessRewindFailed: ("%@ に接続できませんでした", "Couldn't connect to %@"),
    .harnessRewindFailedNote: ("会話は変わっていません", "The conversation is unchanged"),
    .harnessRewindEarlier: ("さらに前", "Earlier"),
    .harnessRewindRestore: ("元に戻す", "Restore"),
    .harnessSlashCommandLayer: ("コマンド", "Command"),
    .harnessSlashModelDesc: (
      "親セッションのモデルを切り替える",
      "Switch the parent session model"
    ),
    .harnessStatusModelSwitching: ("切替中…", "Switching…"),
    .harnessStatusModelUnset: ("既定", "Default"),
    .harnessStatusSessionCount: ("%lld セッション", "%lld sessions"),
    .harnessStatusNextTurn: ("%@ · 次ターン反映", "%@ · Next turn"),
    .harnessStatusEffortUnset: ("effort 未設定", "effort not set"),
    .harnessStatusApprovalNextTurnHelp: (
      "進行中のターンは Allow all のまま継続しています。即座に止めるには中断してください。",
      "An active turn is still running with Allow all. Stop the conversation to interrupt immediately."
    ),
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
    .harnessModelBlockerEffortChanging: (
      "effort を変更しています…",
      "Changing effort…"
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
    .harnessSessionsPaletteEmpty: ("セッションはありません。", "No sessions."),
    .harnessStashCount: ("Stash %lld", "Stash %lld"),
    .harnessStashOpenHelp: ("Stash を開く", "Open Stash"),
    .harnessStashOpenShortcutHelp: ("Stash を開く (⌃S)", "Open Stash (⌃S)"),
    .harnessStashSaveComposer: ("Stash へ保存", "Save to Stash"),
    .harnessStashSaveComposerHelp: ("Stash (⌃S)", "Stash (⌃S)"),
    .harnessStashEmpty: ("Stash はありません", "Stash is empty"),
    .harnessStashAddRow: ("Stash を追加", "Add to Stash"),
    .harnessStashAddPlaceholder: ("Stash に追加…", "Add to Stash…"),
    .harnessStashEditField: ("Stash を編集", "Edit Stash"),
    .harnessStashClose: ("閉じる", "Close"),
    .harnessStashSave: ("保存", "Save"),
    .harnessStashAdd: ("追加", "Add"),
    .harnessStashDelete: ("削除", "Delete"),
    .harnessStashSend: ("送信", "Send"),
    .harnessStashSendToQueue: ("予約へ送信", "Send to queue"),
    .harnessStashSendShortcutHelp: ("%@ (⌘↵)", "%@ (⌘↵)"),
    .harnessSessionWaitingBadge: ("待ち %lld", "%lld waiting"),
    .harnessApprovalPaletteNextTurnNotice: (
      "Ask・Auto への変更は次ターンから反映されます（Allow all は即時自動承認されます。進行中のターンを止めるには中断してください）。",
      "Changes to Ask or Auto take effect on the next turn "
        + "(Allow all auto-approves immediately; interrupt to stop active turns)."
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
    .harnessApprovalBlockerEffortChanging: (
      "effort の変更中は承認ポリシーを切り替えられません。",
      "Cannot switch approval policy while changing effort."
    ),
    .harnessApprovalBlockerNotReady: (
      "親セッションが接続完了状態ではないため承認ポリシーを切り替えられません。",
      "Cannot switch approval policy while the parent session is not ready."
    ),
    .harnessModelPopoverPlaceholder: ("モデルや CLI を検索…", "Search models or CLIs…"),
    .harnessModelPopoverDefaultModel: ("既定モデル", "Default model"),
    .harnessModelPopoverStartCustom: ("%@ で「%@」を指定して開始", "Start %@ with “%@”"),
    .harnessModelPopoverDraftCustom: ("%@ で「%@」を指定", "Use %@ with “%@”"),
    .harnessModelPopoverUncached: ("未取得", "Not loaded"),
    .harnessModelPopoverAdapterMissing: ("未導入", "Not installed"),
    .harnessModelPopoverAdapterError: ("設定エラー", "Setup error"),
    .harnessModelPopoverOpenSettings: ("設定 ›", "Settings ›"),
    .harnessModelPopoverFetchAction: ("取得", "Load"),
    .harnessModelProbeUnknownTarget: (
      "設定したカスタムコマンドからモデル候補の取得先を特定できません。",
      "Cannot determine where to load model options from the configured custom command."
    ),
    .harnessModelPopoverFetchModels: ("モデル候補を取得", "Load model options"),
    .harnessModelPopoverFetchingModels: ("モデル候補を取得中…", "Loading model options…"),
    .harnessModelPopoverRefetchModels: ("モデル候補を再取得", "Reload model options"),
    .harnessModelPopoverInvalidModelId: (
      "「%@」はモデル ID として指定できません。",
      "“%@” is not a valid model ID."
    ),
    .harnessModelPopoverHandingOff: ("親 CLI を切り替えています…", "Switching the parent CLI…"),
    .harnessModelPopoverBlockedInquiries: (
      "確認待ちのため切替不可", "Unavailable while confirmation is pending"
    ),
    .harnessModelPopoverBlockedChildren: ("子稼働中は切替不可", "Unavailable while subagents run"),
    .harnessEffortDefaultHeading: ("既定の effort", "Default effort"),
    .harnessEffortConversationHeading: ("この会話の effort", "Effort for this conversation"),
    .harnessEffortUnset: ("未設定", "Not set"),
    .harnessEffortCLISetting: ("CLI の設定: %@", "CLI setting: %@"),
    .harnessEffortDefault: ("既定", "Default"),
    .harnessEffortRecommended: ("推奨", "Recommended"),
    .harnessEffortFetching: ("effort の候補を取得中…", "Loading effort options…"),
    .harnessEffortUnavailable: (
      "このモデルの effort の候補を取得できませんでした。",
      "Could not load effort options for this model."
    ),
    .harnessEffortUnsupported: (
      "このモデルでは effort を変更できません。",
      "Effort cannot be changed for this model."
    ),
    .harnessEffortErrorFallback: ("effort の変更に失敗しました。", "Failed to change the effort."),
    .harnessEffortBlockerClosing: (
      "会話が終了処理中のため effort を変更できません。",
      "Cannot change effort while the conversation is closing."
    ),
    .harnessEffortBlockerNotReady: (
      "親セッションが接続完了状態ではないため effort を変更できません。",
      "Cannot change effort while the parent session is not ready."
    ),
    .harnessEffortBlockerModelSwitching: (
      "モデル切替の実行中は effort を変更できません。",
      "Cannot change effort while switching models."
    ),
    .harnessEffortBlockerApprovalSwitching: (
      "承認ポリシーの切替中は effort を変更できません。",
      "Cannot change effort while switching approval policy."
    ),
    .harnessEffortBlockerChanging: ("effort を変更しています…", "Changing effort…"),
    .harnessUsageContextHeading: ("コンテキスト", "Context"),
    .harnessUsageQuotaHeading: ("CLI 使用量", "CLI Usage"),
    .harnessUsageReservedLabel: ("温存", "Reserved"),
    .harnessUsageReservedInline: ("温存中", "Reserved"),
    .harnessUsageReserveOnHelp: (
      "全 workspace で温存し、自動選択から外します。",
      "Reserve across all workspaces and exclude from automatic selection."
    ),
    .harnessUsageReserveOffHelp: (
      "全 workspace で温存を解除し、自動選択に戻します。", "Allow automatic selection again across all workspaces."
    ),
    .harnessUsageFallbackSettingsHelp: (
      "優先順・切替しきい値（≥%d%%）", "Priority and switch threshold (≥%d%%)"
    ),
    .harnessUsageRefresh: ("更新", "Refresh"),
    .harnessUsageActiveTag: ("使用中", "In use"),
    .harnessUsageLoading: ("取得中…", "Loading…"),
    .harnessUsageUnavailable: ("取得なし", "Not available"),
    .harnessUsageTokens: ("%@ / %@ tokens", "%@ / %@ tokens"),
    .harnessUsageFooterHelp: ("コンテキストと CLI 使用量", "Context and CLI usage"),
    .harnessTransientErrorDismiss: ("閉じる", "Dismiss"),
  ]
}
