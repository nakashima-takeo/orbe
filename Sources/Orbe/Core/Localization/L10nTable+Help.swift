import Foundation

extension L10n {
  static let helpTable: [L10nKey: (ja: String, en: String)] = [
    .helpSearchPlaceholder: ("ショートカットを検索…", "Search shortcuts…"),
    .helpHitCountOne: ("%lld 件", "%lld match"),
    .helpHitCountOther: ("%lld 件", "%lld matches"),
    .helpCatBasics: ("基本操作", "Basics"),
    .helpCatAllShortcuts: ("すべて", "All"),
    .helpCatGeneral: ("全般", "General"),
    .helpCatWorkspaceTabs: ("ワークスペース・タブ", "Workspaces & Tabs"),
    .helpCatAgents: ("エージェント", "Agents"),
    .helpCatViewEdit: ("表示・編集", "View & Edit"),
    .helpTopSubtitle: (
      "全ショートカットは検索または左のカテゴリから", "Search or pick a category on the left for all shortcuts"
    ),
    .helpLegendTitle: ("エージェントステータス", "Agent status"),
    .helpLegendWorking: ("作業中", "Working"),
    .helpLegendWaiting: ("入力・確認待ち", "Waiting for input"),
    .helpLegendDone: ("完了", "Finished"),
    .helpLegendIdle: ("しばらく動きなし", "No recent activity"),
    .helpKeyFilterChip: ("%@ を含む", "Contains %@"),
    .helpKeyboardCaption: (
      "行にホバー / 実際にキーを押すと光る · キーをクリックでそのキーを含むものだけに絞り込み",
      "Hover a row or press keys to light them up · click a key to filter by it"
    ),
    .helpFooterType: ("そのままタイプで検索", "Just type to search"),
    .helpFooterEscClose: ("閉じる", "close"),
    .helpShortcutHelp: ("ヘルプ / チートシート", "Help / cheat sheet"),
    .helpShortcutSettings: ("設定を開く", "Open settings"),
    .helpShortcutToggleWindowPin: ("ウィンドウの最前面固定を切替", "Toggle always on top"),
    .helpShortcutOpenEditor: ("cwd を GUI エディタで開く", "Open cwd in GUI editor"),
    .helpShortcutToggleEditorFace: ("エディターを開く・閉じる", "Show or hide the editor"),
    .helpShortcutPeekTabFace: (
      "押している間、エディターの下の端末・ハーネスを表示", "Hold to show Terminal / Harness under editor"
    ),
    .helpShortcutSaveDocument: ("エディターのファイルを保存", "Save the editor file"),
    .helpShortcutToggleEditorSidebar: ("エディターのサイドバーを開く・閉じる", "Show or hide the editor sidebar"),
    .helpShortcutToggleEditorItemList: (
      "エディターのファイルの一覧を開く・閉じる", "Show or hide the editor's file list"
    ),
    .helpShortcutNextEditorScreen: ("エディターの次の画面へ", "Next editor screen"),
    .helpShortcutPrevEditorScreen: ("エディターの前の画面へ", "Previous editor screen"),
    .helpShortcutFindInProject: ("プロジェクト全体を検索", "Search the whole project"),
    .helpShortcutScmCommit: ("ソース管理のメッセージでコミット", "Commit from the Source Control message"),
    .helpShortcutScmCommitAndPush: (
      "ソース管理のメッセージでコミットしてプッシュ", "Commit and push from the Source Control message"
    ),
    .helpShortcutCloseWindow: ("画面を閉じる", "Close Window"),
    .helpShortcutSwitchWorkspace: (
      "ワークスペースを切り替え・作成", "Switch / create workspace"
    ),
    .helpShortcutWorktreePalette: (
      "ブランチ・Issue・PR から新しいタブ", "Tab from branch/issue/PR"
    ),
    .helpShortcutNewTab: ("shell のタブ", "New shell tab"),
    .helpShortcutClosedAgents: ("閉じた会話", "Closed conversations"),
    .helpShortcutRenameTab: ("タブをリネーム", "Rename tab"),
    .helpShortcutNextTab: ("次のタブへ", "Next tab"),
    .helpShortcutPrevTab: ("前のタブへ", "Previous tab"),
    .helpShortcutCloseTab: ("タブを閉じる", "Close tab"),
    .helpShortcutLaunchDefaultAgent: ("デフォルトエージェントを起動", "Launch default agent"),
    .helpShortcutAgentPalette: ("エージェント起動パレット", "Agent launch palette"),
    .helpShortcutHarnessModel: ("モデルを切替（ハーネス）", "Switch model (Harness)"),
    .helpShortcutHarnessPrevTurn: ("前の発言へ（ハーネス）", "Previous message (Harness)"),
    .helpShortcutHarnessNextTurn: ("次の発言へ（ハーネス）", "Next message (Harness)"),
    .helpShortcutHarnessPrevSession: ("前のセッションへ（ハーネス）", "Previous session (Harness)"),
    .helpShortcutHarnessNextSession: ("次のセッションへ（ハーネス）", "Next session (Harness)"),
    .helpShortcutHarnessToggleLogs: (
      "作業とログをすべて開く・閉じる（ハーネス）", "Show or hide all steps and logs (Harness)"
    ),
    .helpShortcutHarnessInterrupt: ("会話を中断（ハーネス）", "Interrupt the conversation (Harness)"),
    .helpShortcutHarnessRewind: (
      "会話を巻き戻し・応答中は中断（ハーネス）",
      "Rewind the conversation, or interrupt a response (Harness)"
    ),
    .helpShortcutHarnessStash: (
      "入力中の文を Stash へ保存・一覧を開閉（ハーネス）",
      "Save message to Stash or toggle the list (Harness)"
    ),
    .helpShortcutAttentionPalette: (
      "Attention パレット（要対応のタブ）", "Attention palette (tabs needing you)"
    ),
    .helpShortcutFind: (
      "検索（端末・エディター・ハーネス）", "Find (Terminal, Editor, Harness)"
    ),
    .helpShortcutScrollTop: (
      "先頭へ移動（端末・エディター・ハーネス）", "Jump to top (Terminal, Editor, Harness)"
    ),
    .helpShortcutScrollBottom: (
      "末尾へ移動（端末・エディター・ハーネス）", "Jump to bottom (Terminal, Editor, Harness)"
    ),
    .helpShortcutCopy: ("コピー（選択範囲）", "Copy selection"),
    .helpShortcutPaste: ("ペースト", "Paste"),
    .helpShortcutFontLarger: ("文字を大きく（端末・ハーネス）", "Increase font size (Terminal, Harness)"),
    .helpShortcutFontSmaller: ("文字を小さく（端末・ハーネス）", "Decrease font size (Terminal, Harness)"),
    .helpShortcutFontReset: ("文字サイズをリセット（端末・ハーネス）", "Reset font size (Terminal, Harness)"),
  ]
}
