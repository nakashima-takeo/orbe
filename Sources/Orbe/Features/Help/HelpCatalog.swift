import Foundation

/// ⌘H ヘルプの静的カタログ（ショートカット一覧・キーボード物理配列・チップ記号）。worktree パレットとタブ追加メニューのキーヒント、Home の tips のキーもここから引く。
/// Orbe が割り当てるキー（`Keybindings`）の行は命令を持つ。行のキーがその命令を返すこと、⌘・⌘⇧ で押して命令を返す
/// キーにはどれも行があること（意図して載せない従のキーはテストの許可一覧に挙げる）はテストが守る。手で棚卸しするのは命令を持たない行
/// （メニュー・libghostty の既定・面の中のキー〔エディター面のソース管理のメッセージ欄・画面の循環の ⌃Tab / ⌃⇧Tab・
/// ハーネスだけの働きを持つキー〕・修飾のジェスチャ〔⌘⌘・⌥ の長押し〕）だけ。
/// 表示キー表記・ラベル・カテゴリ・combo はプレゼンテーション情報でコードから導出できないため
/// 静的に持ち、内部整合（combo⊆KB・表示キーと combo の一致・厳選⊆カテゴリ行・表示キー一意）は HelpCatalogTests が機械保証する。
/// 載せ方の決まりのうち、機械保証があるのは、タブ左右移動の「矢印が主・括弧が従」（厳選は矢印だけ・一覧は矢印が先）だけ。
enum HelpCatalog {
  /// 一覧の 1 行（1 バインド。同義コマンドの別キーも独立行）。
  /// `action` はこのキーで `Keybindings` が返す命令。Orbe が割り当てないキーは nil。
  /// `combo` はキーボード可視化で点灯する物理キー id 列（`keyboard` の id 語彙）。
  struct Row {
    let key: String
    let label: L10nKey
    let action: ChromeAction?
    let combo: [String]
  }

  /// カテゴリ（サイドバー・一覧のグループ見出し）。
  struct Group {
    let title: L10nKey
    let rows: [Row]
  }

  /// 全ショートカット。並びはトップビュー厳選の導出順（全般 → ワークスペース・タブ → … → 表示・編集）を兼ねる。
  /// 掲載は「押せば必ず効く」ものに限る。
  static let all: [Group] = [
    Group(
      title: .helpCatGeneral,
      rows: [
        Row(key: "⌘H", label: .helpShortcutHelp, action: .toggleHelp, combo: ["cmd", "h"]),
        Row(key: "⌘,", label: .helpShortcutSettings, action: .showSettings, combo: ["cmd", ","]),
        Row(
          key: "⌘⇧P", label: .helpShortcutToggleWindowPin, action: .toggleWindowPin,
          combo: ["cmd", "shift", "p"]),
        Row(
          key: "⌘E", label: .helpShortcutToggleEditorFace, action: .toggleEditorFace,
          combo: ["cmd", "e"]),
        // ⌥ だけの長押し。⌘⌘ と同じく画面に書けないジェスチャなので、ここに載せる。combo は ⌥ 単独（修飾のみの combo は
        // ⌘⌘ とこの 2 行）。
        Row(key: "⌥", label: .helpShortcutPeekTabFace, action: nil, combo: ["opt"]),
        Row(
          key: "⌘S", label: .helpShortcutSaveDocument, action: .saveDocument,
          combo: ["cmd", "s"]),
        Row(
          key: "⌘B", label: .helpShortcutToggleEditorSidebar, action: .toggleEditorSidebar,
          combo: ["cmd", "b"]),
        Row(
          key: "⌘P", label: .helpShortcutToggleEditorItemList, action: .toggleEditorItemList,
          combo: ["cmd", "p"]),
        Row(key: "⌃⇥", label: .helpShortcutNextEditorScreen, action: nil, combo: ["ctrl", "tab"]),
        Row(
          key: "⌃⇧⇥", label: .helpShortcutPrevEditorScreen, action: nil,
          combo: ["ctrl", "shift", "tab"]),
        Row(
          key: "⌘⇧F", label: .helpShortcutFindInProject, action: .findInProject,
          combo: ["cmd", "shift", "f"]),
        Row(key: "↵", label: .helpShortcutScmCommit, action: nil, combo: ["return"]),
        Row(
          key: "⌘↵", label: .helpShortcutScmCommitAndPush, action: nil, combo: ["cmd", "return"]),
        Row(
          key: "⌘⇧E", label: .helpShortcutOpenEditor, action: .openEditor,
          combo: ["cmd", "shift", "e"]),
        Row(key: "⌘Q", label: .helpShortcutQuit, action: nil, combo: ["cmd", "q"]),
      ]),
    Group(
      title: .helpCatWorkspaceTabs,
      rows: [
        Row(
          key: "⌘⇧S", label: .helpShortcutSwitchWorkspace, action: .switchWorkspace,
          combo: ["cmd", "shift", "s"]),
        Row(
          key: "⌘⇧X", label: .helpShortcutWorktreePalette, action: .showWorktreePalette,
          combo: ["cmd", "shift", "x"]),
        Row(key: "⌘T", label: .helpShortcutNewTab, action: .newTab, combo: ["cmd", "t"]),
        Row(
          key: "⌘⇧T", label: .helpShortcutClosedAgents, action: .showClosedAgentsPalette,
          combo: ["cmd", "shift", "t"]),
        Row(key: "⌘R", label: .helpShortcutRenameTab, action: .rename, combo: ["cmd", "r"]),
        Row(
          key: "⌘⇧→", label: .helpShortcutNextTab, action: .nextTab,
          combo: ["cmd", "shift", "right"]),
        Row(
          key: "⌘⇧←", label: .helpShortcutPrevTab, action: .prevTab,
          combo: ["cmd", "shift", "left"]),
        Row(
          key: "⌘⇧]", label: .helpShortcutNextTab, action: .nextTab,
          combo: ["cmd", "shift", "]"]),
        Row(
          key: "⌘⇧[", label: .helpShortcutPrevTab, action: .prevTab,
          combo: ["cmd", "shift", "["]),
        Row(key: "⌘W", label: .helpShortcutCloseTab, action: .closeTab, combo: ["cmd", "w"]),
      ]),
    Group(
      title: .helpCatAgents,
      rows: [
        Row(
          key: "⌘⇧C", label: .helpShortcutLaunchDefaultAgent, action: .launchDefaultAgent,
          combo: ["cmd", "shift", "c"]),
        Row(
          key: "⌘⇧A", label: .helpShortcutAgentPalette, action: .showAgentPalette,
          combo: ["cmd", "shift", "a"]),
        // ⌘ の素タップ×2。画面のどこにも書けない発見不能なジェスチャなので、可視の入口である
        // ここに必ず載せる。combo は ⌘ 単独＝点灯する物理キーそのもの（修飾のみの combo は、この行と ⌥ の行の 2 行）。
        Row(key: "⌘⌘", label: .helpShortcutAttentionPalette, action: nil, combo: ["cmd"]),
        // 以下は、ハーネスだけの働きを持つ局所キー（chrome は先取りしない）。
        Row(key: "⌘M", label: .helpShortcutHarnessModel, action: nil, combo: ["cmd", "m"]),
        Row(key: "⌥↑", label: .helpShortcutHarnessPrevTurn, action: nil, combo: ["opt", "ud"]),
        Row(key: "⌥↓", label: .helpShortcutHarnessNextTurn, action: nil, combo: ["opt", "ud"]),
        Row(
          key: "⌘⌥↑", label: .helpShortcutHarnessPrevSession, action: nil,
          combo: ["cmd", "opt", "ud"]),
        Row(
          key: "⌘⌥↓", label: .helpShortcutHarnessNextSession, action: nil,
          combo: ["cmd", "opt", "ud"]),
        Row(key: "⌃O", label: .helpShortcutHarnessToggleLogs, action: nil, combo: ["ctrl", "o"]),
        Row(key: "⌃C", label: .helpShortcutHarnessInterrupt, action: nil, combo: ["ctrl", "c"]),
        Row(key: "⌃S", label: .helpShortcutHarnessStash, action: nil, combo: ["ctrl", "s"]),
      ]),
    Group(
      title: .helpCatViewEdit,
      rows: [
        Row(key: "⌘F", label: .helpShortcutFind, action: .find, combo: ["cmd", "f"]),
        Row(key: "⌘↑", label: .helpShortcutScrollTop, action: .scrollToTop, combo: ["cmd", "ud"]),
        Row(
          key: "⌘↓", label: .helpShortcutScrollBottom, action: .scrollToBottom,
          combo: ["cmd", "ud"]),
        Row(key: "⌘C", label: .helpShortcutCopy, action: nil, combo: ["cmd", "c"]),
        Row(key: "⌘V", label: .helpShortcutPaste, action: nil, combo: ["cmd", "v"]),
        Row(
          key: "⌘+", label: .helpShortcutFontLarger, action: .increaseFontSize,
          combo: ["cmd", "="]),
        Row(
          key: "⌘-", label: .helpShortcutFontSmaller, action: .decreaseFontSize,
          combo: ["cmd", "-"]),
        Row(key: "⌘0", label: .helpShortcutFontReset, action: .resetFontSize, combo: ["cmd", "0"]),
      ]),
  ]

  /// トップビュー（基本操作）に出す厳選セット（カテゴリ → 表示キー列）。
  static let topPicks: [L10nKey: [String]] = [
    .helpCatGeneral: ["⌘H", "⌘,", "⌘⇧E", "⌘Q"],
    .helpCatWorkspaceTabs: ["⌘⇧S", "⌘⇧X", "⌘T", "⌘⇧→"],
    .helpCatAgents: ["⌘⇧C", "⌘⇧A", "⌘⌘"],
  ]

  /// トップビュー用グループ（`all` から combo を保持したまま導出。行ホバーのキーボード点灯に使う）。
  static let topGroups: [Group] =
    all
    .filter { topPicks[$0.title] != nil }
    .map { g in
      Group(title: g.title, rows: g.rows.filter { topPicks[g.title]?.contains($0.key) == true })
    }

  /// 命令に割り当てたキーの表示文字（命令を持つ最初の行の `key`）。
  static func key(for action: ChromeAction) -> String {
    guard let row = all.lazy.flatMap(\.rows).first(where: { $0.action == action }) else {
      preconditionFailure("ヘルプの一覧に \(action) の行が無い")
    }
    return row.key
  }

  /// 試し押しとして扱う組み合わせか（該当行を光らせ、検索欄へは渡さない）。どれかの行の `combo` との完全一致で決める。
  /// 修飾のみの組み合わせと修飾を含まない組み合わせは除く。前者を許すと、他のショートカットを試し押しする途中の
  /// ⌘ や ⌥ の押下でも毎回 ⌘⌘ や ⌥ の行のハイライトと自動スクロールが走る。後者は検索欄へのタイプ（↵ も検索欄が
  /// 受ける）で、行に一致させると、該当行を見せるために絞り込みが解除され、検索語が消える。
  static func isTrialCombo(_ combo: Set<String>) -> Bool {
    !combo.isSubset(of: modifierKeys) && !combo.isDisjoint(with: modifierKeys)
      && all.contains { $0.rows.contains { Set($0.combo) == combo } }
  }

  /// 全ショートカット件数（サイドバー「すべて」の件数）。
  static let totalCount = all.reduce(0) { $0 + $1.rows.count }

  /// キーボード物理配列の 1 キー。`width` は 1 単位（U）に対する倍率。
  struct Key {
    let id: String
    let width: CGFloat
    let label: String

    init(_ id: String, _ width: CGFloat = 1, _ label: String? = nil) {
      self.id = id
      self.width = width
      self.label = label ?? id.uppercased()
    }
  }

  /// キーボード物理 6 段配列（ANSI 配列）。
  static let keyboard: [[Key]] = [
    [
      Key("esc", 1.5, "esc"), Key("f1", 1.125, "F1"), Key("f2", 1.125, "F2"),
      Key("f3", 1.125, "F3"), Key("f4", 1.125, "F4"), Key("f5", 1.125, "F5"),
      Key("f6", 1.125, "F6"), Key("f7", 1.125, "F7"), Key("f8", 1.125, "F8"),
      Key("f9", 1.125, "F9"), Key("f10", 1.125, "F10"), Key("f11", 1.125, "F11"),
      Key("f12", 1.125, "F12"),
    ],
    [
      Key("`"), Key("1"), Key("2"), Key("3"), Key("4"), Key("5"), Key("6"), Key("7"),
      Key("8"), Key("9"), Key("0"), Key("-"), Key("="), Key("delete", 2, "⌫"),
    ],
    [
      Key("tab", 1.5, "⇥"), Key("q"), Key("w"), Key("e"), Key("r"), Key("t"), Key("y"),
      Key("u"), Key("i"), Key("o"), Key("p"), Key("["), Key("]"), Key("\\", 1.5, "\\"),
    ],
    [
      Key("caps", 1.75, "⇪"), Key("a"), Key("s"), Key("d"), Key("f"), Key("g"), Key("h"),
      Key("j"), Key("k"), Key("l"), Key(";"), Key("'"), Key("return", 2.25, "⏎"),
    ],
    [
      Key("shift", 2.25, "⇧"), Key("z"), Key("x"), Key("c"), Key("v"), Key("b"), Key("n"),
      Key("m"), Key(","), Key("."), Key("/"), Key("rshift", 2.75, "⇧"),
    ],
    [
      Key("fn", 1, "fn"), Key("ctrl", 1, "⌃"), Key("opt", 1, "⌥"), Key("cmd", 1.25, "⌘"),
      Key("space", 5.5, ""), Key("rcmd", 1.25, "⌘"), Key("ropt", 1, "⌥"),
      Key("left", 1, "◀"), Key("ud", 1, "▲\n▼"), Key("right", 1, "▶"),
    ],
  ]

  /// 修飾キー id。
  static let modifierKeys: Set<String> = [
    "shift", "rshift", "caps", "cmd", "rcmd", "opt", "ropt", "ctrl", "fn",
  ]

  /// 下寄せラベルで描くキー id（修飾キーと tab / return / delete）。
  static let bottomLabelKeys = modifierKeys.union(["tab", "return", "delete"])

  /// combo id → 表示記号（キー絞り込みチップ用）。無ければ id の大文字。
  static let symbols: [String: String] = [
    "cmd": "⌘", "shift": "⇧", "ctrl": "⌃", "opt": "⌥", "tab": "⇥", "return": "⏎",
    "esc": "esc", "space": "space", "delete": "⌫",
    "left": "◀", "right": "▶", "ud": "▲▼",
  ]

  /// combo id のチップ表示（記号があれば記号、無ければ大文字）。
  static func symbol(for id: String) -> String {
    symbols[id] ?? id.uppercased()
  }

  /// ショートカットに登場するキーの集合（キーボード可視化の明暗・クリック可否に使う）。
  static let usedKeys: Set<String> = Set(all.flatMap { $0.rows.flatMap(\.combo) })
}
