import Foundation

enum HelpCatalog {
  struct Row {
    let key: String
    let label: L10nKey
    let action: ChromeAction?
    let combo: [String]
  }

  struct Group {
    let title: L10nKey
    let rows: [Row]
  }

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
        Row(key: "⌘Q", label: .helpShortcutCloseWindow, action: nil, combo: ["cmd", "q"]),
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
        Row(key: "⌘⌘", label: .helpShortcutAttentionPalette, action: nil, combo: ["cmd"]),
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
        Row(key: "esc esc", label: .helpShortcutHarnessRewind, action: nil, combo: ["esc"]),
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

  static let topPicks: [L10nKey: [String]] = [
    .helpCatGeneral: ["⌘H", "⌘,", "⌘⇧E", "⌘Q"],
    .helpCatWorkspaceTabs: ["⌘⇧S", "⌘⇧X", "⌘T", "⌘⇧→"],
    .helpCatAgents: ["⌘⇧C", "⌘⇧A", "⌘⌘"],
  ]

  static let topGroups: [Group] =
    all
    .filter { topPicks[$0.title] != nil }
    .map { g in
      Group(title: g.title, rows: g.rows.filter { topPicks[g.title]?.contains($0.key) == true })
    }

  static func key(for action: ChromeAction) -> String {
    guard let row = all.lazy.flatMap(\.rows).first(where: { $0.action == action }) else {
      preconditionFailure("ヘルプの一覧に \(action) の行が無い")
    }
    return row.key
  }

  static func isTrialCombo(_ combo: Set<String>) -> Bool {
    !combo.isSubset(of: modifierKeys) && !combo.isDisjoint(with: modifierKeys)
      && all.contains { $0.rows.contains { Set($0.combo) == combo } }
  }

  static let totalCount = all.reduce(0) { $0 + $1.rows.count }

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

  static let modifierKeys: Set<String> = [
    "shift", "rshift", "caps", "cmd", "rcmd", "opt", "ropt", "ctrl", "fn",
  ]

  static let bottomLabelKeys = modifierKeys.union(["tab", "return", "delete"])

  static let symbols: [String: String] = [
    "cmd": "⌘", "shift": "⇧", "ctrl": "⌃", "opt": "⌥", "tab": "⇥", "return": "⏎",
    "esc": "esc", "space": "space", "delete": "⌫",
    "left": "◀", "right": "▶", "ud": "▲▼",
  ]

  static func symbol(for id: String) -> String {
    symbols[id] ?? id.uppercased()
  }

  static let usedKeys: Set<String> = Set(all.flatMap { $0.rows.flatMap(\.combo) })
}
