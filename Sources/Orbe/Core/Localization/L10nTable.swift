import Foundation

/// UI 文言の辞書（`L10nKey` → 日英）と言語別のルックアップ。`LocalizationStore` と AppKit `MainMenu` の
/// 両方がここを通す（`language == .ja` 分岐を 1 箇所へ集約）。全 `L10nKey` の網羅は `L10nCompletenessTests`。
/// 辞書はドメイン分冊（本体＋`L10nTable+Settings.swift`＋`L10nTable+Help.swift`＋
/// `L10nTable+Attention.swift`＋`L10nTable+WorktreePalette.swift`＋`L10nTable+ClosedAgents.swift`＋
/// `L10nTable+Tasks.swift`＋`L10nTable+Automation.swift`＋`L10nTable+Secretary.swift`＋`L10nTable+Board.swift`＋
/// `L10nTable+PullRequest.swift`＋`L10nTable+SourceControl.swift`＋`L10nTable+ItemList.swift`＋
/// `L10nTable+Explorer.swift`＋`L10nTable+TabAddMenu.swift`＋`L10nTable+Diff.swift`＋
/// `L10nTable+Harness.swift`＋`L10nTable+HarnessInteraction.swift`＋`L10nTable+HarnessSettings.swift`＋
/// `L10nTable+HarnessAdapters.swift`＋
/// `L10nTable+HarnessAdapterErrors.swift`＋`L10nTable+HarnessFallbackRecovery.swift`＋
/// `L10nTable+HarnessExtensions.swift`）を `table` が結合する。
enum L10n {
  static let table: [L10nKey: (ja: String, en: String)] =
    baseTable
    .merging(settingsTable) { a, _ in a }
    .merging(helpTable) { a, _ in a }
    .merging(attentionTable) { a, _ in a }
    .merging(worktreePaletteTable) { a, _ in a }
    .merging(closedAgentsTable) { a, _ in a }
    .merging(tasksTable) { a, _ in a }
    .merging(automationTable) { a, _ in a }
    .merging(secretaryTable) { a, _ in a }
    .merging(boardTable) { a, _ in a }
    .merging(pullRequestTable) { a, _ in a }
    .merging(itemListTable) { a, _ in a }
    .merging(sourceControlTable) { a, _ in a }
    .merging(explorerTable) { a, _ in a }
    .merging(tabAddMenuTable) { a, _ in a }
    .merging(diffTable) { a, _ in a }
    .merging(harnessTable) { a, _ in a }
    .merging(harnessInteractionTable) { a, _ in a }
    .merging(harnessSettingsTable) { a, _ in a }
    .merging(harnessAdaptersTable) { a, _ in a }
    .merging(harnessAdapterErrorsTable) { a, _ in a }
    .merging(harnessFallbackRecoveryTable) { a, _ in a }
    .merging(harnessExtensionsTable) { a, _ in a }

  private static let baseTable: [L10nKey: (ja: String, en: String)] = [
    // MARK: Menu
    .menuServices: ("サービス", "Services"),
    .menuHide: ("%@を隠す", "Hide %@"),
    .menuHideOthers: ("ほかを隠す", "Hide Others"),
    .menuShowAll: ("すべてを表示", "Show All"),
    .menuQuit: ("%@を終了", "Quit %@"),
    .menuEdit: ("編集", "Edit"),
    .menuUndo: ("取り消す", "Undo"),
    .menuRedo: ("やり直す", "Redo"),
    .menuCut: ("カット", "Cut"),
    .menuCopy: ("コピー", "Copy"),
    .menuPaste: ("ペースト", "Paste"),
    .menuSelectAll: ("すべてを選択", "Select All"),

    // MARK: Quit confirm
    .quitConfirmTitle: ("実行中のプロセスがあります", "A process is still running"),
    .quitConfirmMessage: ("終了するとプロセスは中断されます。", "Quitting will interrupt the process."),
    .quitConfirmQuit: ("終了", "Quit"),
    .quitConfirmCancel: ("キャンセル", "Cancel"),

    // MARK: Language select
    .languageSelectTitle: ("言語を選択", "Choose Language"),
    .languageSelectHint: ("↑↓ 選択   ↵ 決定", "↑↓ Select   ↵ Confirm"),
    .settingsLanguageLabel: ("言語", "Language"),
    .settingsLanguageBreadcrumb: ("‹ 言語", "‹ Language"),
    .settingsSubHintApply: ("↵ 設定   ←/esc 戻る", "↵ Set   ←/esc Back"),

    // MARK: Common
    .commonLoading: ("読み込み中…", "Loading…"),
    .commonCancel: ("キャンセル", "Cancel"),

    // MARK: Git
    .gitTimedOut: ("git から応答が無いため中断しました", "Stopped: no response from git"),

    // MARK: Relative date
    .relativeJustNow: ("たった今", "just now"),
    .relativeAgo: ("%@前", "%@ ago"),
    .elapsedMinutes: ("%lld分", "%lldm"),
    .elapsedHours: ("%lld時間", "%lldh"),
    .elapsedDays: ("%lld日", "%lldd"),
    .durationSeconds: ("%lld 秒", "%llds"),
    .durationMinutes: ("%lld 分 %lld 秒", "%lldm %llds"),
    .durationHours: ("%lld 時間 %lld 分", "%lldh %lldm"),

    // MARK: Agent（共有）
    .agentNotFoundCLI: (
      "エージェント CLI が見つかりません（claude / codex / agy）",
      "No agent CLI found (claude / codex / agy)"
    ),
    .agentStateWorking: ("実行中", "Working"),
    .agentStateWaiting: ("入力待ち", "Waiting"),
    .agentStateDone: ("完了", "Done"),
    .agentStateIdle: ("アイドル", "Idle"),
    .agentStateDormant: ("休眠", "Dormant"),

    // MARK: Onboarding
    .onboardingBegin: ("始める", "Get started"),
    .onboardingDetecting: ("CLI を検出中…", "Detecting CLIs…"),
    .onboardingIntro: (
      "エージェントプラグイン（状態の通知と、Orbe を操作する MCP サーバー）を各 CLI に導入して始めます",
      "We'll install the agent plugin (status hooks and an MCP server that controls Orbe) into each CLI to begin"
    ),
    .onboardingWelcome: ("Orbe へようこそ", "Welcome to Orbe"),
    .onboardingInstalling: ("プラグインを導入中 · %lld/%lld 完了", "Installing plugins · %lld/%lld done"),
    .onboardingHintDetecting: ("検出中…", "Detecting…"),
    .onboardingHintBegin: ("↵ 始める", "↵ Get started"),
    .onboardingHintSelectBegin: ("↑↓ デフォルト選択   ↵ 始める", "↑↓ Pick default   ↵ Get started"),
    .onboardingStatusWaiting: ("待機", "Waiting"),
    .onboardingStatusInstalling: ("導入中…", "Installing…"),
    .onboardingStatusDone: ("導入済み", "Installed"),
    .onboardingStatusFailed: ("失敗", "Failed"),
    .onboardingStatusSkipped: ("スキップ", "Skipped"),

    // MARK: Workspace 作成カード
    .wsCreateTitle: ("新規ワークスペース", "New workspace"),
    .wsCreateEscBack: ("esc 戻る", "esc Back"),
    .wsFieldPath: ("パス", "Path"),
    .wsFieldName: ("名前", "Name"),
    .wsFollowPath: ("パス", "path"),
    .wsFollowURL: ("URL", "URL"),
    .wsHintMove: ("↑↓ 移動", "↑↓ Move"),
    .wsHintComplete: ("⇥ 補完", "⇥ Complete"),
    .wsSuggestionCountOne: ("%lld 件", "%lld result"),
    .wsSuggestionCountOther: ("%lld 件", "%lld results"),
    .wsCreateOpen: ("作成して開く", "Create and open"),
    .wsCreateGuideLead: ("作成すると ", "Creates "),
    .wsCreateGuideOpenTail: (" が開きます", " on create"),
    .wsFolderMissing: ("フォルダが存在しません", "Folder doesn't exist"),
    .wsSourceFolder: ("既存フォルダ", "Existing folder"),
    .wsCloneGuideTail: (" が clone されます", " on clone"),
    .wsCloneEmptyHint: ("リポジトリ URL と clone 先を入力", "Enter a repository URL and clone destination"),
    .wsFieldRepoURL: ("リポジトリ URL", "Repository URL"),
    .wsFieldCloneDest: ("clone 先", "Clone into"),
    .wsCloneDestNote: ("フォルダは作成時に作られます", "The folder is created on create"),
    .wsCloning: ("clone 中…", "Cloning…"),
    .wsLinkedFollowing: ("⌁ %@に追従中", "⌁ following %@"),
    .wsUnlinkRelink: ("リンク解除中 — 再リンク", "Unlinked — relink"),

    // MARK: Workspace パレット
    .wsPalettePlaceholder: ("workspace を切替", "Switch workspace"),
    .wsPaletteHintList: (
      "↵ 切替/作成   → 詳細   esc 閉じる", "↵ Switch/Create   → Details   esc Close"
    ),
    .wsPaletteHintSubmenu: ("↵ 実行   ← 戻る   esc 閉じる", "↵ Run   ← Back   esc Close"),
    .wsRenamePlaceholder: ("新しい名前", "New name"),
    .wsRenameHint: ("↵ 改名を確定   esc 取消", "↵ Confirm rename   esc Cancel"),
    .wsSetDirPlaceholder: ("ディレクトリのパス", "Directory path"),
    .wsSetDirHint: ("↵ ディレクトリを確定   esc 取消", "↵ Confirm directory   esc Cancel"),
    .wsCreateFlowRow: ("＋ 新規ワークスペース — パスから作成", "＋ New workspace — create from a path"),
    .wsCreateFlowRowNamed: (
      "＋ 新規ワークスペース \"%@\" — パスから作成", "＋ New workspace \"%@\" — create from a path"
    ),
    .wsActionRename: ("改名", "Rename"),
    .wsActionSetDir: ("ディレクトリ", "Directory"),
    .wsActionClose: ("削除", "Delete"),

    // MARK: Search バー
    .searchPlaceholder: ("検索", "Search"),
    .searchNoMatch: ("一致なし", "No matches"),
    .searchMatchesOne: ("%lld 件", "%lld match"),
    .searchMatchesOther: ("%lld 件", "%lld matches"),

    // MARK: Editor 起動・タブ改名
    .editorNotFoundTitle: ("エディタが見つかりません", "No editor found"),
    .editorNotFoundMessage: (
      "VS Code・Cursor・Windsurf・Zed・Sublime のいずれかを PATH に追加するか、$VISUAL／$EDITOR に GUI エディタを設定してください。",
      "Add one of VS Code, Cursor, Windsurf, Zed, or Sublime to your PATH, or set a GUI editor in $VISUAL/$EDITOR."
    ),

    // MARK: Editor 面（空・使えないときの表示）
    .editorEmptyLead: ("ファイルを開いて編集を開始", "Open a file to start editing"),
    .editorEmptySearchProject: ("プロジェクト全体を検索", "Search the whole project"),
    .editorEmptyBackToTerminal: ("ターミナルへ戻る", "Back to terminal"),
    .editorEmptyBackToHarness: ("ハーネスへ戻る", "Back to harness"),
    .editorUnavailable: ("表示できません", "Unavailable"),
    .editorScmUnavailableTitle: ("変更を表示できません", "Can’t Show Changes"),
    .editorScmNoChanges: ("変更なし", "No Changes"),
    .editorScmNoChangesLead: ("作業ツリーは HEAD と同じです。", "The working tree matches HEAD."),
    .editorPrNone: ("プルリクエストなし", "No Pull Request"),
    .editorPrNoneLead: (
      "このブランチのプルリクエストは、まだありません。", "This branch doesn’t have a pull request yet."
    ),
    .editorPrUnavailableTitle: ("プルリクエストを表示できません", "Can’t Show the Pull Request"),

    // MARK: Editor 面（骨: 上のバー）
    .editorScreenChanges: ("Changes", "Changes"),
    .editorScreenPullRequest: ("PR", "PR"),
    .editorScreenFiles: ("Files", "Files"),
    .editorBarHideSidebar: ("サイドバーを閉じる", "Hide Sidebar"),
    .editorBarShowSidebar: ("サイドバーを開く", "Show Sidebar"),
    .editorBarShowTerminal: ("端末を表示", "Show Terminal"),
    .editorBarShowHarness: ("ハーネスを表示", "Show Harness"),
    .editorFindPlaceholder: ("ファイル内を検索", "Find in File"),

    // MARK: Editor 面（プロジェクト検索）
    .editorSearchTitle: ("検索", "Search"),
    .editorSearchPlaceholder: ("検索", "Search"),
    .editorSearchMatchCase: ("大文字と小文字を区別 (⌥⌘C)", "Match Case (⌥⌘C)"),
    .editorSearchWholeWord: ("単語単位で検索 (⌥⌘W)", "Match Whole Word (⌥⌘W)"),
    .editorSearchRegex: ("正規表現を使用 (⌥⌘R)", "Use Regular Expression (⌥⌘R)"),
    .editorSearchBackToTree: ("ツリーに戻る", "Back to Tree"),
    .editorSearchStop: ("止める", "Stop"),
    // 件数の文: %1$@ はファイル数の句、%2$@ は結果数の句（日英で語順が違う）。
    .editorSearchSummary: ("%1$@内に %2$@", "%2$@ in %1$@"),
    .editorSearchFilesOne: ("%lld ファイル", "%lld file"),
    .editorSearchFilesOther: ("%lld ファイル", "%lld files"),
    .editorSearchResultsOne: ("%lld 件の結果", "%lld result"),
    .editorSearchResultsOther: ("%lld 件の結果", "%lld results"),
    .editorSearchLimited: (
      "結果は一部だけです。検索を絞り込んでください。",
      "Only some of the results are shown. Narrow down your search."
    ),
    .editorSearchNoResults: (
      "結果がありません。除外の設定と .gitignore を確認してください。",
      "No results found. Review your excludes and your .gitignore files."
    ),
    .editorSearchInvalidRegex: ("正規表現が正しくありません。", "Invalid regular expression."),
    .editorSearchCouldNotStart: ("検索を始められませんでした。", "Could not start the search."),

    // MARK: Editor 面（未保存の確認・外部変更の上書き）
    .editorUnsavedTitle: ("未保存の変更があります", "You have unsaved changes"),
    .editorUnsavedMessageOne: (
      "%lld 件の文書に未保存の変更があります。保存しますか？",
      "%lld document has unsaved changes. Do you want to save it?"
    ),
    .editorUnsavedMessageOther: (
      "%lld 件の文書に未保存の変更があります。保存しますか？",
      "%lld documents have unsaved changes. Do you want to save them?"
    ),
    .editorUnsavedSave: ("保存", "Save"),
    .editorUnsavedDiscard: ("保存しない", "Don't Save"),
    .editorOverwriteTitle: ("ディスク上で変更されています", "The file has changed on disk"),
    .editorOverwriteMessage: (
      "外で書き換えられた内容を、この文書の本文で上書きしますか？",
      "Overwrite the changes made outside Orbe with this document's contents?"
    ),
    .editorOverwriteConfirm: ("上書き", "Overwrite"),
    .editorOmittedCharacters: ("ほか %@字", "%@ more"),

    // MARK: Link
    .linkConfirmTitle: ("端末出力のリンクを開きますか？", "Open Link from Terminal Output?"),
    .linkConfirmTitleEditor: ("エディターのリンクを開きますか？", "Open Link from Editor?"),
    .linkConfirmTitleHarness: ("ハーネスのリンクを開きますか？", "Open Link from Harness?"),
    .linkConfirmMessage: (
      "このリンクは「%@」で開かれます。宛先に心当たりがあり、信頼できる場合だけ開いてください。",
      "This link will open in “%@”. Open it only if you recognize and trust the destination."
    ),
    .linkConfirmMessageDefaultApp: (
      "このリンクは既定のアプリで開かれます。宛先に心当たりがあり、信頼できる場合だけ開いてください。",
      "This link will open in the default application. Open it only if you recognize and trust the destination."
    ),
    .linkConfirmMessageExternalGitRepo: (
      "現在の作業ツリー外の git リポジトリに含まれるファイルです。Orbe で開くと、そのリポジトリの設定で git が実行されます。",
      "This file belongs to a git repository outside the current worktree. "
        + "Opening it in Orbe runs git with that repository’s configuration."
    ),
    .linkConfirmMessageOutside: (
      "会話の作業場所の外にある項目です。「%@」で開かれます。宛先に心当たりがあり、信頼できる場合だけ開いてください。",
      "This item is outside the conversation’s working location. It will open in “%@”. "
        + "Open it only if you recognize and trust the destination."
    ),
    .linkConfirmMessageOutsideDefaultApp: (
      "会話の作業場所の外にある項目です。既定のアプリで開かれます。宛先に心当たりがあり、信頼できる場合だけ開いてください。",
      "This item is outside the conversation’s working location. "
        + "It will open in the default application. "
        + "Open it only if you recognize and trust the destination."
    ),
    .linkConfirmOpen: ("開く", "Open Link"),
    .linkOpen: ("リンクを開く", "Open Link"),
    .linkCopy: ("リンクをコピー", "Copy Link"),
    .linkBlockedTitle: ("Orbe はこのリンクを開きませんでした", "Orbe Blocked This Link"),
    .linkBlockedOK: ("OK", "OK"),
    .linkBlockedMalformed: (
      "対象が Orbe の開ける形のリンクではありません（scheme や宛先が無い、ファイルに query や fragment が付いている等）。",
      "The target is not a link Orbe can open (no scheme, no recipient, or a file link with a query or fragment)."
    ),
    .linkBlockedUnsafeCharacters: (
      "対象に不可視文字または改行文字が含まれています。",
      "The target contains invisible or line-breaking characters."
    ),
    .linkBlockedInvalidWeb: (
      "web の対象に有効なホストがありません。", "The web target does not contain a valid host."
    ),
    .linkBlockedRemoteFile: (
      "ファイルの対象がこの Mac 以外のホストを指しています。",
      "The file target names a host other than this Mac."
    ),
    .linkBlockedInaccessibleFile: (
      "ローカルの対象が存在しないか、通常のファイル／ディレクトリではありません。",
      "The local target does not exist or is not a regular file or directory."
    ),
    .linkBlockedUnsafeFile: (
      "ローカルの対象がアプリ・実行形式か、別の場所を指す転送ファイルです。",
      "The local target is an application, an executable, or a file that forwards to another location."
    ),

    // MARK: Tab context menu
    .tabMenuResetAgentState: ("エージェント状態をリセット", "Reset Agent State"),

    // MARK: Agent palette
    .agentPaletteSetDefault: ("デフォルトに設定", "Set as default"),
    .agentPaletteHintList: ("↵ 起動   → 詳細   esc 閉じる", "↵ Launch   → Details   esc Close"),

    // MARK: Update
    .menuCheckForUpdates: ("更新を確認…", "Check for Updates…"),
    .settingsUpdateLabel: ("アップデート", "Updates"),
    .settingsUpdateBreadcrumb: ("‹ アップデート", "‹ Updates"),
    .settingsUpdateHint: ("↵ 実行/切替   ←/esc 戻る", "↵ Apply/Toggle   ←/esc Back"),
    .updateToastTitle: ("アップデートの準備ができました", "Update ready to install"),
    .updateToastAutoApply: ("次回終了時に自動で適用されます", "Applies automatically on next quit"),
    .updateToastManualApply: ("「今すぐ再起動」で適用されます", "Applies via “Restart Now”"),
    .updateRestartNow: ("今すぐ再起動", "Restart Now"),
    .updateShowChanges: ("変更内容", "What’s New"),
    .updateSheetTitle: ("%@ の変更内容", "What’s New in %@"),
    .updateVerifiedLine: (
      "Developer ID 署名と公証を検証済み", "Developer ID signature and notarization verified"
    ),
    .updateRestartAndUpdate: ("再起動して更新", "Restart & Update"),
    .updateCloseButton: ("閉じる", "Close"),
    .updateSheetFootnote: ("閉じても終了時に自動で適用されます", "Closing still applies the update on quit"),
    .updateStateNotChecked: ("まだ確認していません", "Not checked yet"),
    .updateStateCheckDisabled: (
      "このビルドでは更新を確認しません", "This build doesn’t check for updates"
    ),
    .updateStateChecking: ("アップデートを確認中…", "Checking for updates…"),
    .updateStateDownloading: ("%@ をダウンロード中", "Downloading %@"),
    .updateStateUpToDate: ("最新です", "Up to date"),
    .updateStateFailedTitle: ("ダウンロードに失敗しました", "Download failed"),
    .updateStateFailedHint: (
      "接続を確認してください。次回の自動確認でも再試行します",
      "Check your connection. It will retry on the next automatic check"
    ),
    .updateRetry: ("再試行", "Retry"),
    .updateStateWaiting: ("%@ 適用待ち", "%@ ready to install"),
    .updateWaitingApplyOnQuit: ("終了時に自動で更新されます", "Updates automatically on quit"),
    .updateWaitingApplyManual: ("「今すぐ再起動」で適用されます", "Applies via “Restart Now”"),
    .updateCurrentVersion: ("現在のバージョン", "Current version"),
    .updateLastChecked: ("最終確認: %@", "Last checked: %@"),
    .updateLastCheckedNever: ("最終確認: —", "Last checked: —"),
    .updateAutoCheckLabel: ("自動でアップデートを確認", "Check for updates automatically"),
    .updateAutoCheckSub: ("1日1回、バックグラウンドで", "Once a day, in the background"),
    .updateAutoDownloadLabel: ("自動でダウンロード", "Download automatically"),
    .updateAutoDownloadSub: ("署名の検証まで済ませておく", "Verifies the signature ahead of time"),
    .updateAutoInstallLabel: ("終了時に自動で適用", "Install automatically on quit"),
    .updateAutoInstallSub: ("オフにすると再起動ボタンからのみ", "When off, install only via the restart button"),
    .updateCheckNow: ("今すぐ確認", "Check Now"),
  ]

  /// 型付きキーを指定言語の文言へ引く。網羅はテストで保証（欠落は開発時にクラッシュで気づく）。
  static func string(_ key: L10nKey, _ language: Language) -> String {
    let entry = table[key]!
    return language == .ja ? entry.ja : entry.en
  }

  /// 位置引数付きテンプレートを指定言語で埋める。
  static func format(_ key: L10nKey, _ language: Language, _ args: CVarArg...) -> String {
    String(format: string(key, language), arguments: args)
  }
}
