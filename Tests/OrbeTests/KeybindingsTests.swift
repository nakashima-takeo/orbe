import AppKit
import XCTest

@testable import Orbe

/// chrome が先取りするキー（surface へ転送しない操作）を守る。壊れると、ヘルプに載っているのに
/// 押しても効かないショートカットや、ヘルプに無いまま端末から奪われるキーが生まれる。
final class KeybindingsTests: OrbeTestCase {
  /// 矢印キーは specialKey の unicode（charactersIgnoringModifiers）から判定されるため、その文字で生成する。
  private func arrow(_ k: NSEvent.SpecialKey, _ flags: NSEvent.ModifierFlags = .command) -> NSEvent
  {
    .key(String(UnicodeScalar(k.rawValue)!), flags)
  }

  /// 意図してヘルプに載せない従のキー。⌘⇧= は `+` の字として文字を大きくする（同じ命令の ⌘+ の行が載っている）。
  private let unlistedSecondaryKeys: Set = ["⌘⇧="]

  /// ヘルプの各行が名乗る命令と、そのキーを押したときに chrome が先取りする命令は一致する（命令を持たない行のキーは
  /// 先取りしない）。ヘルプ（人が読む掲載）と Keybindings（キーの振り分け）は別々に書かれた 2 つの正本で、どちらか片方だけを
  /// 変えると落ちる。
  func testEachHelpRowNamesTheCommandItsKeyTakes() {
    for row in HelpCatalog.all.flatMap(\.rows) {
      XCTAssertEqual(
        Keybindings.chromeAction(for: event(for: row)), row.action,
        "ヘルプの \(row.key) の行の命令と、押したときに chrome が先取りする命令が違う")
    }
  }

  /// キーボードのどのキーも、⌘・⌘⇧・⌘⌥ で押して chrome が先取りするなら、そのキーの行がヘルプにある。キーごとと命令ごとの
  /// 両方で見る。キーごとに見るので、載っている命令に別のキーを足しただけでも落ちる。命令ごとに見るので、物理キーを共有する
  /// 行（⌘↑・⌘↓）の片方を消したときや、許可一覧のキーをヘルプに無い命令へ振り直したときも落ちる。許可一覧に挙げたキーは、
  /// 今も先取りしていることまで確かめる（使われなくなった許可を残さない）。
  func testEveryKeyChromeTakesHasAHelpRow() {
    let rows = HelpCatalog.all.flatMap(\.rows)
    let listed = Set(
      rows.filter { $0.action != nil }.map { row in
        let main = row.combo.first { !HelpCatalog.modifierKeys.contains($0) } ?? ""
        return label(
          key: main, shift: row.combo.contains("shift"), option: row.combo.contains("opt"))
      })
    var unlistedTaken: Set<String> = []
    var takenActions: Set<ChromeAction> = []
    for id in HelpCatalog.keyboard.flatMap({ $0 }).map(\.id) {
      for (shift, option) in [(false, false), (true, false), (false, true)] {
        let actions = event(key: id, shift: shift, option: option).compactMap {
          Keybindings.chromeAction(for: $0)
        }
        guard !actions.isEmpty else { continue }
        takenActions.formUnion(actions)
        let key = label(key: id, shift: shift, option: option)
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

  /// 端末やエディターに届くべきキーは奪わない。⌘ の無いキー、Opt / Ctrl を併せたキーは奪わない
  /// （surface 側の super+alt 系の keybind を遮蔽しない）。
  func testKeysOwnedByTheFaceAreNotTaken() {
    XCTAssertNil(Keybindings.chromeAction(for: .key("t", [])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("t", [.control])))
    // ⌘← / ⌘→ は行頭・行末移動。
    XCTAssertNil(Keybindings.chromeAction(for: arrow(.rightArrow)))
    XCTAssertNil(Keybindings.chromeAction(for: arrow(.leftArrow)))
    XCTAssertNil(Keybindings.chromeAction(for: arrow(.upArrow, [.command, .shift])))
    XCTAssertNil(Keybindings.chromeAction(for: arrow(.downArrow, [.command, .shift])))
    // 全選択・切り取り・分割など、mac と端末の慣習のキー。
    for chars in ["a", "d"] {
      XCTAssertNil(Keybindings.chromeAction(for: .key(chars)), "⌘\(chars)")
    }
    XCTAssertNil(Keybindings.chromeAction(for: .key("D", [.command, .shift])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("H", [.command, .shift])))
    // Opt / Ctrl 併用。⌘⌥H は macOS の「ほかを隠す」、⌘⌥I のみブラウザ Console 開閉として受理する。
    XCTAssertNil(Keybindings.chromeAction(for: .key("h", [.command, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("e", [.command, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key(",", [.command, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("S", [.command, .shift, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("I", [.command, .shift, .option])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("i", [.command, .option, .control])))
    XCTAssertNil(Keybindings.chromeAction(for: .key("f", [.command, .control])))
    XCTAssertEqual(
      Keybindings.chromeAction(for: .key("i", [.command, .option])), .browserToggleConsole)
  }

  /// ChromeHostingView は window レベルでタブ非依存 window コマンド（availableWithoutTabs）だけを
  /// 横取りし、surface 操作系（⌘W closeTab）や content 依存コマンド（⌘R renameTab）は
  /// 素通しする（0タブでもタブ非依存キーが届き、他は surface 経由 no-op のまま、の切り分けの機構部分）。
  /// libghostty 非依存（surface を作らず AppShell の SwiftUI ルートだけ構築する）。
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

    for browserOnly in [
      NSEvent.key("l"), .key("j"), .key("O", [.command, .shift]), .key("i", [.command, .option]),
    ] {
      _ = view.performKeyEquivalent(with: browserOnly)
    }
    XCTAssertEqual(
      handled, [.newTab, .showWorktreePalette, .openEditor],
      "ブラウザ所有 4 キーは 0 タブ時でも window レベルで横取りしない")
  }

  /// ブラウザ所有 4 キー（⌘L・⌘J・⌘⇧O・⌘⌥I）は `owner == .browser` かつ `windowCommand == nil` であり、
  /// 共有キー 6 種（⌘F・⌘+・⌘-・⌘0・⌘P・⌘⇧C）はブラウザ焦点時のみ `.browser(...)` へ振り分けられる。
  func testBrowserOwnedKeysAndSharedToolRouting() {
    struct BrowserOwnedCase {
      let event: NSEvent
      let action: ChromeAction
      let browserAction: BrowserKeyAction
    }
    let browserOwned: [BrowserOwnedCase] = [
      .init(event: .key("l"), action: .browserFocusAddressBar, browserAction: .focusAddressBar),
      .init(event: .key("j"), action: .browserDownloads, browserAction: .toggleDownloads),
      .init(
        event: .key("O", [.command, .shift]), action: .browserOpenExternal,
        browserAction: .openExternal),
      .init(
        event: .key("i", [.command, .option]), action: .browserToggleConsole,
        browserAction: .toggleConsole),
    ]
    for item in browserOwned {
      let action = Keybindings.chromeAction(for: item.event)
      XCTAssertEqual(action, item.action)
      XCTAssertEqual(action?.owner, .browser)
      XCTAssertNil(action?.windowCommand)
      XCTAssertEqual(action?.browserRouting, .browser(item.browserAction))
    }

    let sharedPromoted: [(ChromeAction, BrowserKeyAction)] = [
      (.find, .find),
      (.increaseFontSize, .zoomIn),
      (.decreaseFontSize, .zoomOut),
      (.resetFontSize, .resetZoom),
      (.toggleEditorItemList, .printPage),
      (.launchDefaultAgent, .copyCleanURL),
    ]
    for (action, expectedBrowserAction) in sharedPromoted {
      XCTAssertNotEqual(action.owner, .browser)
      XCTAssertEqual(action.browserRouting, .browser(expectedBrowserAction))
    }
    XCTAssertEqual(ChromeAction.toggleEditorSidebar.browserRouting, .block)

    // ⌘T はブラウザの新しいタブ、⌘⇧X はブラウザに焦点があっても worktree パレット。
    XCTAssertEqual(Keybindings.chromeAction(for: .key("t"))?.browserRouting, .browser(.newTab))
    XCTAssertEqual(
      Keybindings.chromeAction(for: .key("X", [.command, .shift]))?.browserRouting,
      .window(.showWorktreePalette))
  }

  // MARK: - 補助

  /// US 配列で ⇧ を併せたときの文字（記号キー）。
  private static let shiftedSymbols: [String: String] = [
    "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*",
    "9": "(", "0": ")", "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"",
    ",": "<", ".": ">", "/": "?",
  ]

  /// 物理キー 1 つ（`HelpCatalog.keyboard` の id）を ⌘（＋⇧/⌥）で押した出来事。文字を持たないキーは nil。
  private func event(key id: String, shift: Bool, option: Bool = false) -> [NSEvent] {
    var flags: NSEvent.ModifierFlags = .command
    if shift { flags.insert(.shift) }
    if option { flags.insert(.option) }
    switch id {
    case "left": return [arrow(.leftArrow, flags)]
    case "right": return [arrow(.rightArrow, flags)]
    case "ud": return [arrow(.upArrow, flags), arrow(.downArrow, flags)]
    case "return": return [.key("\r", flags)]
    default:
      guard id.count == 1 else { return [] }
      guard shift else { return [.key(id, flags)] }
      return [.key(Self.shiftedSymbols[id] ?? id.uppercased(), flags)]
    }
  }

  /// ヘルプの 1 行を押した出来事（⌘↑ / ⌘↓ は同じ物理キー `ud` を共有するので表示キーで分ける。↵・⌃⇥・⌃⇧⇥ は ⌘ を
  /// 併せないので表示キーで引く）。
  private func event(for row: HelpCatalog.Row) -> NSEvent {
    switch row.key {
    case "⌘↑": return arrow(.upArrow)
    case "⌘↓": return arrow(.downArrow)
    case "⌘⌘": return .key("", .command)
    case "⌥": return .key("", .option)
    case "↵": return .key("\r", [])
    case "⌃⇥": return .key("\t", .control)
    case "⌃⇧⇥": return .key("\u{19}", [.control, .shift])
    default:
      let main = row.combo.first { !HelpCatalog.modifierKeys.contains($0) } ?? ""
      return event(
        key: main, shift: row.combo.contains("shift"), option: row.combo.contains("opt")
      ).first ?? .key("", .command)
    }
  }

  /// 物理キー 1 つを修飾つきで書いた表示（`⌘⇧=` など。許可一覧と失敗の文に使う）。
  private func label(key id: String, shift: Bool, option: Bool) -> String {
    "⌘" + (shift ? "⇧" : "") + (option ? "⌥" : "") + id
  }
}
