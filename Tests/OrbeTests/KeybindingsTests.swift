import AppKit
import XCTest

@testable import Orbe

final class KeybindingsTests: OrbeTestCase {
  private func arrow(_ k: NSEvent.SpecialKey, _ flags: NSEvent.ModifierFlags = .command) -> NSEvent
  {
    .key(String(UnicodeScalar(k.rawValue)!), flags)
  }

  private let unlistedSecondaryKeys: Set = ["⌘⇧="]

  func testEachHelpRowNamesTheCommandItsKeyTakes() throws {
    for row in HelpCatalog.all.flatMap(\.rows) {
      XCTAssertEqual(
        Keybindings.chromeAction(for: try event(for: row)), row.action,
        "ヘルプの \(row.key) の行の命令と、押したときに chrome が先取りする命令が違う")
    }
  }

  func testEveryKeyChromeTakesHasAHelpRow() {
    let rows = HelpCatalog.all.flatMap(\.rows)
    let listed = Set(
      rows.filter { $0.action != nil }.map { row in
        let main = row.combo.first { !HelpCatalog.modifierKeys.contains($0) } ?? ""
        return label(key: main, modifiers(of: row))
      })
    var unlistedTaken: Set<String> = []
    var takenActions: Set<ChromeAction> = []
    for id in HelpCatalog.keyboard.flatMap({ $0 }).map(\.id) {
      for flags: NSEvent.ModifierFlags in [.command, [.command, .shift], [.command, .option]] {
        let actions = events(key: id, flags).compactMap { Keybindings.chromeAction(for: $0) }
        guard !actions.isEmpty else { continue }
        takenActions.formUnion(actions)
        let key = label(key: id, flags)
        if unlistedSecondaryKeys.contains(key) {
          unlistedTaken.insert(key)
        } else {
          XCTAssertTrue(listed.contains(key), "\(key) を押すと chrome が先取りするのに、ヘルプに行が無い")
        }
      }
    }
    XCTAssertEqual(unlistedTaken, unlistedSecondaryKeys, "許可一覧のキーが、もう先取りされていない")
    XCTAssertEqual(
      takenActions, Set(rows.compactMap(\.action)), "chrome が先取りするのに、ヘルプに載っていない命令がある")
  }

  func testKeysOwnedByTheFaceAreNotTaken() {
    XCTAssertNil(Keybindings.chromeAction(for: .key("t", [])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("t", [.control])))
    XCTAssertNil(Keybindings.chromeAction(for: arrow(.rightArrow)))
    XCTAssertNil(Keybindings.chromeAction(for: arrow(.leftArrow)))
    XCTAssertNil(Keybindings.chromeAction(for: arrow(.upArrow, [.command, .shift])))
    XCTAssertNil(Keybindings.chromeAction(for: arrow(.downArrow, [.command, .shift])))
    for chars in ["a", "d"] {
      XCTAssertNil(Keybindings.chromeAction(for: .key(chars)), "⌘\(chars)")
    }
    XCTAssertNil(Keybindings.chromeAction(for: .key("D", [.command, .shift])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("H", [.command, .shift])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("h", [.command, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("e", [.command, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key(",", [.command, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("S", [.command, .shift, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("f", [.command, .control])))
  }

  func testChromeHostingViewInterceptsTabIndependentCommandsOnly() {
    let model = AppShellModel(statusModel: StatusRowModel(), content: NSView())
    let view = ChromeHostingView(
      rootView: AppShell(
        model: model, translucency: ChromeTranslucency(), agentIconResolver: AgentIconResolver(),
        fontResolver: ChromeFontResolver(), localization: LocalizationStore(language: .en)))
    var handled: [WindowCommand] = []
    view.onWindowCommand = { command in
      handled.append(command)
      return true
    }

    XCTAssertTrue(view.performKeyEquivalent(with: .key("t")), "⌘T（新しいタブ）は横取りして処理する")
    XCTAssertEqual(handled, [.newTab], "⌘T でハンドラが .newTab で1回呼ばれる")

    XCTAssertTrue(
      view.performKeyEquivalent(with: .key("X", [.command, .shift])), "⌘⇧X（worktree パレット）は横取りして処理する"
    )
    XCTAssertEqual(
      handled, [.newTab, .showWorktreePalette], "⌘⇧X でハンドラが .showWorktreePalette で1回呼ばれる")

    XCTAssertTrue(
      view.performKeyEquivalent(with: .key("E", [.command, .shift])), "⌘⇧E（GUI エディタで開く）は横取りして処理する")
    XCTAssertEqual(
      handled, [.newTab, .showWorktreePalette, .openEditor], "⌘⇧E でハンドラが .openEditor で1回呼ばれる")

    _ = view.performKeyEquivalent(with: .key("w"))
    XCTAssertEqual(
      handled, [.newTab, .showWorktreePalette, .openEditor],
      "⌘W（closeTab・surface 操作系）は横取りせずハンドラを呼ばない")

    _ = view.performKeyEquivalent(with: .key("r"))
    XCTAssertEqual(
      handled, [.newTab, .showWorktreePalette, .openEditor],
      "⌘R（renameTab・content 依存）は横取りせず subtree へ流す")
  }

  private static let shiftedSymbols: [String: String] = [
    "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*",
    "9": "(", "0": ")", "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"",
    ",": "<", ".": ">", "/": "?",
  ]

  private struct Modifier {
    let id: String
    let flag: NSEvent.ModifierFlags
    let symbol: String
  }

  private static let modifiers = [
    Modifier(id: "cmd", flag: .command, symbol: "⌘"),
    Modifier(id: "shift", flag: .shift, symbol: "⇧"),
    Modifier(id: "opt", flag: .option, symbol: "⌥"),
    Modifier(id: "ctrl", flag: .control, symbol: "⌃"),
  ]

  private func events(key id: String, _ flags: NSEvent.ModifierFlags) -> [NSEvent] {
    let shift = flags.contains(.shift)
    switch id {
    case "left": return [arrow(.leftArrow, flags)]
    case "right": return [arrow(.rightArrow, flags)]
    case "ud": return [arrow(.upArrow, flags), arrow(.downArrow, flags)]
    case "return": return [.key("\r", flags)]
    case "tab": return [.key(shift ? "\u{19}" : "\t", flags)]
    default:
      guard id.count == 1 else { return [] }
      guard shift else { return [.key(id, flags)] }
      return [.key(Self.shiftedSymbols[id] ?? id.uppercased(), flags)]
    }
  }

  private func event(for row: HelpCatalog.Row) throws -> NSEvent {
    let flags = modifiers(of: row)
    guard let main = row.combo.first(where: { !HelpCatalog.modifierKeys.contains($0) }) else {
      return .key("", flags)
    }
    let candidates = events(key: main, flags)
    return try XCTUnwrap(
      row.key.hasSuffix("↓") ? candidates.last : candidates.first, "\(row.key) の打鍵を作れない")
  }

  private func modifiers(of row: HelpCatalog.Row) -> NSEvent.ModifierFlags {
    NSEvent.ModifierFlags(Self.modifiers.filter { row.combo.contains($0.id) }.map(\.flag))
  }

  private func label(key id: String, _ flags: NSEvent.ModifierFlags) -> String {
    Self.modifiers.filter { flags.contains($0.flag) }.map(\.symbol).joined() + id
  }
}
