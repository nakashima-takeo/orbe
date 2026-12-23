import Foundation

/// Help（⌘H チートシート）ドメインの文言分冊。本体 `L10n.table` が結合する。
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
    .helpCatTerminal: ("ターミナル", "Terminal"),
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
    .helpShortcutToggleEditorFace: ("エディターとターミナルを切替", "Switch editor / terminal"),
    .helpShortcutPeekTerminal: (
      "押している間、エディターの下のターミナルを表示", "Hold to show the terminal under the editor"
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
    .helpShortcutQuit: ("Orbe を終了", "Quit Orbe"),
    .helpShortcutSwitchWorkspace: (
      "ワークスペースを切り替え・作成", "Switch / create workspace"
    ),
    .helpShortcutWorktreePalette: (
      "ブランチ・Issue・PR から新しいタブ", "Tab from branch/issue/PR"
    ),
    .helpShortcutNewTab: ("shell のタブ", "New shell tab"),
    .helpShortcutClosedAgents: ("閉じたエージェント", "Closed agents"),
    .helpShortcutRenameTab: ("タブをリネーム", "Rename tab"),
    .helpShortcutNextTab: ("次のタブへ", "Next tab"),
    .helpShortcutPrevTab: ("前のタブへ", "Previous tab"),
    .helpShortcutCloseTab: ("タブを閉じる", "Close tab"),
    .helpShortcutLaunchDefaultAgent: ("デフォルトエージェントを起動", "Launch default agent"),
    .helpShortcutAgentPalette: ("エージェント起動パレット", "Agent launch palette"),
    .helpShortcutHarnessModel: ("モデルを切替（ハーネス）", "Switch model (Harness)"),
    .helpShortcutHarnessStash: (
      "入力中の文を Stash へ保存・一覧を開閉（ハーネス）",
      "Save message to Stash or toggle the list (Harness)"
    ),
    // 「⌘ を 2 回」はキー表記 ⌘⌘ が語るのでラベルからは落とす（トップ厳選の 1 行に収める）。
    .helpShortcutAttentionPalette: (
      "Attention パレット（要対応のタブ）", "Attention palette (tabs needing you)"
    ),
    .helpShortcutFind: (
      "検索（端末はスクロールバック・エディターはファイル内）", "Find (scrollback in terminal, in file in editor)"
    ),
    .helpShortcutScrollTop: ("スクロールバック先頭へ", "Jump to scrollback top"),
    .helpShortcutScrollBottom: ("スクロールバック末尾へ", "Jump to scrollback bottom"),
    .helpShortcutCopy: ("コピー（選択範囲）", "Copy selection"),
    .helpShortcutPaste: ("ペースト", "Paste"),
    .helpShortcutFontLarger: ("文字を大きく", "Increase font size"),
    .helpShortcutFontSmaller: ("文字を小さく", "Decrease font size"),
    .helpShortcutFontReset: ("文字サイズをリセット", "Reset font size"),
  ]
}
