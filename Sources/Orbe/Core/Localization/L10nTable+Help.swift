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
    .helpCatBrowser: ("ブラウザ", "Browser"),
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
    .helpShortcutOpenEditor: (
      "タブの cwd を GUI エディタで開く（タブが無ければワークスペースの root）",
      "Open tab's cwd in GUI editor (workspace root if no tab)"
    ),
    .helpShortcutToggleEditorFace: ("エディターとターミナルを切替", "Switch editor / terminal"),
    .helpShortcutToggleBrowser: ("ブラウザを開く・閉じる", "Show or hide the browser"),
    .helpShortcutPeekTerminal: (
      "押している間、最上層の 1 枚をめくって下の層を表示", "Hold to peek beneath the top layer"
    ),
    .helpShortcutSaveDocument: (
      "エディターのファイルを保存（ブラウザはサイドバー開閉）",
      "Save editor file (toggle sidebar in browser)"
    ),
    .helpShortcutToggleEditorSidebar: ("エディターのサイドバーを開く・閉じる", "Show or hide the editor sidebar"),
    .helpShortcutToggleEditorItemList: (
      "エディターのファイルの一覧を開閉（ブラウザは印刷 / PDF で保存）",
      "Show or hide the editor's file list (print / save PDF in browser)"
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
    .helpShortcutNewTab: ("shell のタブ（ブラウザは新タブ）", "New shell or browser tab"),
    .helpShortcutClosedAgents: (
      "閉じたエージェント（ブラウザは閉じたタブを復元）",
      "Closed agents (reopen closed tab in browser)"
    ),
    .helpShortcutRenameTab: (
      "タブをリネーム（ブラウザはページを再読込）", "Rename tab (reload page in browser)"
    ),
    .helpShortcutNextTab: ("次のタブへ", "Next tab"),
    .helpShortcutPrevTab: ("前のタブへ", "Previous tab"),
    .helpShortcutCloseTab: (
      "タブを閉じる（ブラウザは TODAY タブ / LIVE を閉じる）",
      "Close tab (TODAY tab / LIVE in browser)"
    ),
    .helpShortcutLaunchDefaultAgent: (
      "デフォルトエージェントを起動（ブラウザは URL をコピー）",
      "Launch default agent (copy clean URL in browser)"
    ),
    .helpShortcutAgentPalette: ("エージェント起動パレット", "Agent launch palette"),
    // 「⌘ を 2 回」はキー表記 ⌘⌘ が語るのでラベルからは落とす（トップ厳選の 1 行に収める）。
    .helpShortcutAttentionPalette: (
      "Attention パレット（要対応のタブ）", "Attention palette (tabs needing you)"
    ),
    .helpShortcutFind: (
      "検索（端末はスクロールバック・エディターはファイル内・ブラウザはページ内）",
      "Find (scrollback in terminal, in file in editor, in page in browser)"
    ),
    .helpShortcutScrollTop: ("スクロールバック先頭へ", "Jump to scrollback top"),
    .helpShortcutScrollBottom: ("スクロールバック末尾へ", "Jump to scrollback bottom"),
    .helpShortcutCopy: ("コピー（選択範囲）", "Copy selection"),
    .helpShortcutPaste: ("ペースト", "Paste"),
    .helpShortcutFontLarger: ("文字を大きく（ブラウザは拡大）", "Increase font size (zoom in browser)"),
    .helpShortcutFontSmaller: ("文字を小さく（ブラウザは縮小）", "Decrease font size (zoom out browser)"),
    .helpShortcutFontReset: (
      "文字サイズをリセット（ブラウザは 100% へ戻す）", "Reset font size (reset zoom in browser)"
    ),
    .helpShortcutBrowserFocusAddressBar: (
      "URL 欄を編集（URL・Google 検索）", "Focus address bar (URL / Google search)"
    ),
    .helpShortcutBrowserDownloads: ("ダウンロード一覧を開閉", "Toggle downloads"),
    .helpShortcutBrowserOpenExternal: ("既定外部ブラウザで開く", "Open in external browser"),
    .helpShortcutBrowserToggleConsole: (
      "Console / Network ドロワーを開閉", "Toggle Console / Network drawer"
    ),
  ]
}
