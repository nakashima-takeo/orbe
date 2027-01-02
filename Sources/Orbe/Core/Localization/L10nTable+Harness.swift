import Foundation

extension L10n {
  static let harnessTable: [L10nKey: (ja: String, en: String)] =
    harnessShellTable
    .merging(harnessStreamStateTable) { a, _ in a }
    .merging(harnessStreamLogTable) { a, _ in a }

  private static let harnessShellTable: [L10nKey: (ja: String, en: String)] = [
    .harnessAgentName: ("harness", "harness"),
    .harnessAttentionConnectFailed: ("接続に失敗しました", "Connection failed"),
    .harnessAttentionDeadlock: (
      "子セッションが親の応答待ちで停止しています",
      "Child sessions are waiting for parent response"
    ),
    .harnessAttentionInquiryCount: ("%lld 件", "%lld"),
    .quitConfirmHarnessTitle: (
      "実行中のハーネス会話があります",
      "A harness conversation is still running"
    ),
    .quitConfirmHarnessMessage: (
      "終了すると稼働中・待ち中の会話は中断され、ここまでの履歴は保存されます。",
      "Quitting will interrupt active or waiting conversations. History up to this point will be saved."
    ),
    .quitConfirmJobTitle: ("実行中のジョブがあります", "A job is still running"),
    .quitConfirmJobMessage: (
      "終了すると実行中のジョブは中断され、自動ではやり直されません。",
      "Quitting will interrupt running jobs. They will not be rerun automatically."
    ),
    .quitConfirmMultipleTitle: ("実行中の処理があります", "Work is still in progress"),
    .harnessCloseConfirmTabTitle: (
      "実行中のハーネス会話があります",
      "A harness conversation is still running"
    ),
    .harnessCloseConfirmTabMessage: (
      "閉じると稼働中・待ち中の会話は中断され、ここまでの履歴は保存されます。",
      "Closing will interrupt active or waiting work. History up to this point will be saved."
    ),
    .harnessCloseConfirmClose: ("閉じる", "Close"),
    .harnessCloseConfirmWorkspaceTitleOne: (
      "この workspace に実行中のハーネス会話があります",
      "A harness conversation is still running in this workspace"
    ),
    .harnessCloseConfirmWorkspaceTitleOther: (
      "この workspace に %lld 件の実行中のハーネス会話があります",
      "%lld harness conversations are still running in this workspace"
    ),
    .harnessCloseConfirmWorkspaceMessage: (
      "削除すると稼働中・待ち中の会話は中断され、ここまでの履歴は保存されます。",
      "Removing this workspace will interrupt active or waiting work. History up to this point will be saved."
    ),
    .jobCloseConfirmWorkspaceTitle: (
      "この workspace に実行中のジョブがあります",
      "A job is still running in this workspace"
    ),
    .jobCloseConfirmWorkspaceMessage: (
      "削除すると実行中のジョブは中断されます。",
      "Removing this workspace will interrupt running jobs."
    ),
    .registeredJobRemoveConfirmTitle: (
      "この workspace に登録したジョブがあります",
      "Jobs are registered in this workspace"
    ),
    .registeredJobRemoveConfirmMessage: (
      "登録したジョブ（%lld 件）も、実行の履歴とジョブの会話ごと削除されます。",
      "Registered jobs (%lld), their run history, and their conversations will also be deleted."
    ),
    .closeConfirmWorkspaceMultipleTitle: (
      "この workspace に実行中の処理があります",
      "Work is still in progress in this workspace"
    ),
    .harnessCloseConfirmRemoveWorkspace: ("削除", "Remove"),
  ]

  private static let harnessStreamStateTable: [L10nKey: (ja: String, en: String)] = [
    .harnessStateDormantTitle: ("休眠中の会話", "Dormant conversation"),
    .harnessStateDormantDetail: (
      "タブを選択すると前回の会話を読み込みます。",
      "Select this tab to load the previous conversation."
    ),
    .harnessStateFatalTitle: ("ACP プロセス終了", "ACP process exited"),
    .harnessStateDbUnavailableTitle: (
      "会話データベース利用不可",
      "Conversation database unavailable"
    ),
    .harnessStateDbUnavailableDetail: (
      "保存先の会話データベースを開けませんでした。他の Orbe プロセスや権限設定を確認してください。",
      "The conversation database could not be opened. Check other Orbe processes and file permissions."
    ),
    .harnessStateCorruptTitle: ("会話データ破損", "Corrupted conversation data"),
    .harnessStateCorruptDetail: (
      "この会話の保存データが破損しているため読み込めません。",
      "This conversation cannot be loaded because its saved data is corrupted."
    ),
    .harnessStateLoadFailedTitle: ("会話読込失敗", "Failed to load conversation"),
    .harnessStateLoadFailedDetail: (
      "保存済みの会話を読み込めませんでした。",
      "The saved conversation could not be loaded."
    ),
    .harnessActionReconnect: ("再接続", "Reconnect"),
    .harnessActionRetry: ("再試行", "Retry"),
    .harnessActionSwitchModel: ("モデルを切替", "Switch model"),
    .harnessActionSelectModel: ("モデルを選択", "Select model"),
    .harnessActionOpenUsage: ("Usage", "Usage"),
    .harnessActionReturnToDraftHelp: ("新しい会話へ戻る", "Return to new conversation"),
    .harnessActionConfigureAdapter: ("ACP アダプタを設定", "Configure ACP adapters"),
    .harnessActionOpen: ("開く", "Open"),
    .harnessOpenFileHelp: ("「%@」を開く", "Open “%@”"),
    .harnessLinkOpenInEditor: ("エディターで開く", "Open in Editor"),
    .harnessLinkCopyPath: ("パスをコピー", "Copy Path"),
    .harnessBannerResuming: (
      "前回の会話を再開しています…",
      "Resuming previous conversation…"
    ),
    .harnessBannerSavedDisconnected: (
      "未接続（過去ログ閲覧中）",
      "Disconnected (viewing saved history)"
    ),
    .harnessBannerAwaitingJob: (
      "ジョブの実行中です。このタブを表示したまま実行が終わると、この会話を続けられます。",
      "A job is running. Keep this tab in view until the run ends to continue this conversation."
    ),
    .harnessBannerAdapterMissingAll: (
      "ACP アダプタ未導入（過去ログ閲覧中）",
      "No ACP adapter installed (viewing saved history)"
    ),
    .harnessBannerAdapterMissingKind: (
      "%@ 用 ACP アダプタ未導入（過去ログ閲覧中）",
      "%@ ACP adapter not installed (viewing saved history)"
    ),
    .harnessBannerSavedFolderMissing: (
      "フォルダが存在しないため続けられません（過去ログ閲覧中）: %@",
      "Can't continue because the folder doesn't exist (viewing saved history): %@"
    ),
    .harnessBannerResumeFailed: ("再開失敗: %@", "Resume failed: %@"),
    .harnessBannerFreshConnectFailed: ("接続失敗: %@", "Connection failed: %@"),
    .harnessBannerFreshFolderMissing: (
      "接続失敗: フォルダが存在しません: %@", "Connection failed: The folder doesn't exist: %@"
    ),
    .harnessBannerFallbackExhausted: (
      "すべての候補が上限到達または温存中のため開始できません",
      "Cannot start because every candidate has reached its limit or is reserved"
    ),
    .harnessBannerFallbackExhaustedRecovery: (
      "すべての候補が上限到達または温存中のため開始できません（最短回復 %@）",
      "Cannot start because every candidate has reached its limit or is reserved (earliest recovery %@)"
    ),
    .harnessBannerFallbackAdapterOnly: (
      "優先順のすべての候補で ACP アダプタを利用できないため開始できません",
      "Cannot start because no candidate in the priority list has a usable ACP adapter"
    ),
    .harnessBannerFatal: ("ACP プロセス終了: %@", "ACP process exited: %@"),
    .harnessBannerNextTurnConnectFailed: ("%@ に接続できませんでした。", "Couldn't connect to %@."),
    .harnessBannerNextTurnSwitchFailed: ("%@ に切り替えられませんでした。", "Couldn't switch to %@."),
    .harnessBannerNextTurnInputReturned: ("発言は送信していません。", " Your message was not sent."),
    .harnessBannerNextTurnWorkStopped: (
      "作業は途中で止まり、発言は送信していません。",
      " The work stopped partway, and your message was not sent."
    ),
    .harnessBannerNextTurnContinue: (
      "続けるには発言を送信してください。", " Send a message to continue."
    ),
    .harnessBreadcrumbRootLabel: ("メイン", "Main"),
    .harnessSessionStateWaitingChild: ("子待ち", "Waiting on child"),
    .harnessSessionStateWaitingParent: ("親待ち", "Waiting on parent"),
    .harnessSessionStateWaitingUser: ("確認待ち", "Waiting for input"),
    .harnessSessionStateFailed: ("失敗", "Failed"),
    .harnessSessionStateCancelled: ("中断", "Cancelled"),
    .harnessStreamEmpty: ("まだ履歴はありません。", "No messages yet."),
    .harnessMarkdownCopy: ("コピー", "Copy"),
    .harnessMarkdownCopied: ("コピー済み", "Copied"),
    .harnessCopyResponse: ("回答をコピー", "Copy Response"),
    .harnessMarkdownTaskChecked: ("完了済みタスク", "Completed task"),
    .harnessMarkdownTaskUnchecked: ("未完了タスク", "Incomplete task"),
  ]

  private static let harnessStreamLogTable: [L10nKey: (ja: String, en: String)] = [
    .harnessHandoffSummaryRecentTurns: ("直近 %lld ターンを引き継ぎ", "Carried over the last %lld turns"),
    .harnessHandoffSummaryChangedFiles: ("変更ファイル %lld 件", "%lld changed files"),
    .harnessHandoffSummaryChildren: (
      "継続可能な子エージェント %lld 件", "%lld resumable subagents"
    ),
    .harnessHandoffSummaryMore: ("ほか %lld 件", "+%lld more"),
    .harnessHandoffToggleHelp: ("引き継ぎ要約を開閉（⌃O）", "Toggle the handoff summary (⌃O)"),
    .harnessLogVerbDelegate: ("委譲", "Delegate"),
    .harnessLogVerbQuestion: ("質問", "Question"),
    .harnessLogVerbReport: ("報告", "Report"),
    .harnessLogVerbFailed: ("失敗", "Failed"),
    .harnessLogVerbAnswer: ("回答", "Answer"),
    .harnessLogVerbNotice: ("通知", "Notice"),
    .harnessLogVerbAutoApproved: ("自動許可", "Auto-allow"),
    .harnessLogVerbApprovalPolicy: ("承認", "Approval"),
    .harnessLogVerbWarning: ("注意", "Warning"),
    .harnessLogVerbCancelled: ("中断", "Interrupted"),
    .harnessLogVerbConnected: ("接続", "Connected"),
    .harnessLogVerbUndelivered: ("未配信", "Undelivered"),
    .harnessWorkStepsOne: ("%lld 件の作業", "%lld step"),
    .harnessWorkStepsOther: ("%lld 件の作業", "%lld steps"),
    .harnessWorkThought: ("思考", "Thought"),
    .harnessWorkThoughtCount: ("思考 %lld 件", "%lld thoughts"),
    .harnessWorkFailedCount: ("失敗 %lld", "%lld failed"),
    .harnessWorkExpandHint: ("詳細を展開します", "Expands the details"),
    .harnessWorkCollapseHint: ("詳細を折りたたみます", "Collapses the details"),
    .harnessTurnSpineRailLabel: ("自分の発言へ移動", "Jump to your messages"),
    .harnessTurnSpineSegmentLabel: ("発言 %lld: %@", "Message %lld: %@"),
    .harnessTurnSpineOverflowAbove: ("前の発言 %lld 件", "%lld earlier messages"),
    .harnessTurnSpineOverflowBelow: ("次の発言 %lld 件", "%lld later messages"),
    .harnessTurnSpineWaitingCount: ("確認待ち %lld", "%lld waiting"),
    .harnessTurnSpineStepsOne: ("%lld ステップ", "%lld step"),
    .harnessTurnSpineStepsOther: ("%lld ステップ", "%lld steps"),
    .harnessLogNoteRunning: ("実行中", "Running"),
    .harnessLogNoteUnknownStatus: ("状態不明", "Unknown"),
    .harnessLogNoteFailed: ("失敗", "Failed"),
    .harnessLogNoteResumed: ("継続", "Resumed"),
    .harnessLogNoteAskParent: ("親へ質問", "Ask parent"),
    .harnessLogNoteQuestionCount: ("%lld 問", "%lld questions"),
    .harnessLogNoteAuto: ("自動", "Auto"),
    .harnessLogNoteGroupOnly: ("組 %@", "Group %@"),
    .harnessLogNoteGroupDelivered: ("組 %@ · 配送済み", "Group %@ · Delivered"),
    .harnessLogNoteGroupHeld: ("組 %@ · 保留", "Group %@ · Held"),
    .harnessLogNoteGroupProgress: ("組 %@ · %lld/%lld", "Group %@ · %lld/%lld"),
    .harnessLogNoteGroupBatchDelivered: ("一括配送", "Batch delivered"),
    .harnessLogNoteGroupWaitingTurnEnd: ("ターン終了待ち・保留", "Waiting turn end · Held"),
    .harnessLogNoteGroupWaitingSessions: ("%@ 待ち・保留", "Waiting %@ · Held"),
    .harnessLogNoteModelSwitched: ("切替", "Switched"),
    .harnessLogNoteApprovalSwitchedNextTurn: ("切替（次ターン反映）", "Switched (next turn)"),
    .harnessLogNoteModelFallback: ("フォールバック", "Fallback"),
    .harnessLogNoteModelRejected: ("拒否", "Rejected"),
    .harnessLogNoteCountOne: ("%lld 件", "%lld item"),
    .harnessLogNoteCountOther: ("%lld 件", "%lld items"),
    .harnessLogNoteDeadlock: ("膠着", "Deadlock"),
    .harnessLogNoteReportDeferred: ("先送り", "Deferred"),
    .harnessLogNoteWaitsCountOne: ("待ち %lld", "%lld wait"),
    .harnessLogNoteWaitsCountOther: ("待ち %lld", "%lld waits"),
    .harnessLogNoteRemainingWaitsOne: ("残存待ち %lld", "%lld remaining wait"),
    .harnessLogNoteRemainingWaitsOther: ("残存待ち %lld", "%lld remaining waits"),
    .harnessLogNoteReconnected: ("再開", "Resumed"),
    .harnessLogNoteConnected: ("接続", "Connected"),
    .harnessLogRejectInterrupted: ("中断", "Interrupted"),
    .harnessLogRejectSkillUnavailable: ("スキル利用不可", "Skill unavailable"),
    .harnessLogRejectAgentUnavailable: ("エージェント利用不可", "Agent unavailable"),
    .harnessLogRejectFallbackExhausted: ("候補なし", "No candidate"),
    .harnessLogRejectGeneric: ("拒否", "Rejected"),
    .harnessLogDeadlockMain: (
      "%@ が親の応答待ちで停止",
      "%@ waiting for parent response"
    ),
    .harnessLogDeadlockGuidance: (
      "待機中の子セッションの内容を確認し、親セッションへ次の指示を送ってください。",
      "Check the waiting child sessions and send the next instruction to the parent session."
    ),
    .harnessLogReportDeferredMain: (
      "次ターン完了まで親への報告を保留",
      "Parent report deferred until next turn completes"
    ),
    .harnessLogCancelByInterrupt: ("利用者により中断", "Interrupted by user"),
    .harnessLogCancelByExit: ("終了に伴い中断", "Interrupted on exit"),
    .harnessLogCancelByModelSwitchFailure: (
      "モデルの切り替え失敗により中断", "Interrupted by model switch failure"
    ),
    .harnessExtensionSourceUser: ("ユーザー", "User"),
    .harnessExtensionSourceRepository: ("リポジトリ", "Repository"),
    .harnessLogDetailAgentLayer: ("エージェント層: %@", "Agent layer: %@"),
    .harnessLogDetailSkill: ("スキル: %@", "Skill: %@"),
    .harnessLogDetailAssignment: ("割当: %@", "Assignment: %@"),
    .harnessLogDetailAssignmentAssigned: ("優先順", "Priority order"),
    .harnessLogDetailAssignmentInherited: ("親継承", "Inherited from parent"),
    .harnessLogDetailAssignmentExplicit: ("明示指定（自動切替なし）", "Explicit (no automatic switching)"),
    .harnessLogDetailAssignmentSoftExplicit: ("明示指定", "Explicit"),
    .harnessBreadcrumbHiddenAncestors: ("途中のセッション", "Intermediate sessions"),
    .harnessLogDetailGroup: ("組: %@", "Group: %@"),
    .harnessLogDetailModel: ("モデル: %@", "Model: %@"),
    .harnessLogDetailSystemPrompt: ("システムプロンプト: %@", "System prompt: %@"),
    .harnessLogDetailTools: ("公開ツール: %@", "Tools: %@"),
    .harnessLogMCPExcludedCommandNotFound: (
      "MCP サーバー「%@」を除外（コマンド未検出）",
      "Excluded MCP server \"%@\" (command not found)"
    ),
    .harnessLogMCPExcludedHTTPUnsupported: (
      "MCP サーバー「%@」を除外（CLI が HTTP 方式に未対応）",
      "Excluded MCP server \"%@\" (the CLI does not support HTTP)"
    ),
    .harnessLogNoteMCPExcludedOne: ("MCP %lld 件除外", "%lld MCP server excluded"),
    .harnessLogNoteMCPExcludedOther: ("MCP %lld 件除外", "%lld MCP servers excluded"),
    .harnessLogDetailGroupHeldTurnEnd: (
      "親のターン終了を待って一括配送されます。",
      "Reports will be delivered together when the parent turn ends."
    ),
    .harnessLogDetailGroupHeldSessions: (
      "未完了メンバー（%@）の完了を待って一括配送されます。",
      "Reports will be delivered together once remaining members (%@) finish."
    ),
    .harnessLogDetailRequestedModel: ("要求モデル: %@", "Requested model: %@"),
    .harnessLogDetailCurrentModel: ("現在モデル: %@", "Current model: %@"),
    .harnessLogDetailModelOptions: ("選択可能モデル: %@", "Available models: %@"),
    .harnessLogDetailApprovalPolicy: ("承認ポリシー: %@", "Approval policy: %@"),
    .harnessLogDetailRequestedMode: ("要求モード: %@", "Requested mode: %@"),
    .harnessLogDetailAppliedMode: ("適用モード: %@", "Applied mode: %@"),
    .harnessLogDetailApprovalNextTurn: (
      "この変更は次ターンから反映されます（進行中のターンは開始時のモードのまま継続中です。即座に止めるには中断してください）。",
      "This change takes effect on the next turn "
        + "(active turns continue under their starting mode; interrupt to stop immediately)."
    ),
    .harnessLogDetailWaitChild: ("子 %@ の完了待ち", "Waiting for child %@"),
    .harnessLogDetailWaitParent: ("親の応答待ち", "Waiting for parent response"),
    .harnessLogDetailWaitUser: ("質問 %@ の回答待ち", "Waiting for answer to %@"),
    .harnessLogDetailOpenChild: ("%@ を開く", "Open %@"),
    .harnessLogBodyTruncated: (
      "表示上限を超えたため残りの内容を省略しました。",
      "Remaining content omitted due to display limit."
    ),
    .harnessDiffHunkSkippedOne: ("⋯ %lld 行省略", "⋯ %lld line hidden"),
    .harnessDiffHunkSkippedOther: ("⋯ %lld 行省略", "⋯ %lld lines hidden"),
    .harnessDiffTruncatedNoticeOne: (
      "残り %lld 行を省略しました。⌘E で全体を確認できます。",
      "%lld more line omitted. Press ⌘E to view the full diff."
    ),
    .harnessDiffTruncatedNoticeOther: (
      "残り %lld 行を省略しました。⌘E で全体を確認できます。",
      "%lld more lines omitted. Press ⌘E to view the full diff."
    ),
    .harnessDiffTruncatedPreviewOne: (
      "残り %lld 行を省略しました。",
      "%lld more line omitted."
    ),
    .harnessDiffTruncatedPreviewOther: (
      "残り %lld 行を省略しました。",
      "%lld more lines omitted."
    ),
    .harnessDiffInputTooLarge: (
      "差分が大きいため表示を省略しました。全体は ⌘E で確認してください。",
      "Diff is too large to display inline. Open in the editor (⌘E) to inspect."
    ),
    .harnessDiffInputTooLargePreview: (
      "差分が大きいため表示を省略しました。",
      "Diff is too large to display inline."
    ),
    .harnessDiffEmpty: ("差分はありません。", "No changes."),
  ]
}
