import AppKit
import XCTest

@testable import Orbe

final class MainMenuTests: OrbeTestCase {

  private func editMenu() -> NSMenu {
    let main = MainMenu.build(appName: "orbe", language: .en)
    guard main.items.count >= 2, let edit = main.items[1].submenu else {
      return NSMenu()
    }
    return edit
  }

  func testEditMenuHasStandardEditingCommandsRoutedToResponderChain() {
    let edit = editMenu()
    XCTAssertTrue(edit.autoenablesItems, "first responder に応じ自動で有効/無効を切り替える")

    let expected: [(key: String, selector: Selector)] = [
      ("x", Selector(("cut:"))),
      ("c", Selector(("copy:"))),
      ("v", Selector(("paste:"))),
      ("a", Selector(("selectAll:"))),
    ]
    for (key, selector) in expected {
      guard let item = edit.items.first(where: { $0.keyEquivalent == key }) else {
        XCTFail("⌘\(key) の項目が無い")
        continue
      }
      XCTAssertEqual(item.action, selector, "⌘\(key) は \(selector) を responder chain へ配る")
      XCTAssertNil(item.target, "target=nil＝first responder（field editor 等）へ配送")
      XCTAssertEqual(item.keyEquivalentModifierMask, [.command], "⌘\(key)（Shift/Opt 無し）で発火")
    }
  }

  func testMenuTitlesFollowLanguage() {
    func title(_ action: Selector, _ language: Language) -> String? {
      let main = MainMenu.build(appName: "Orbe", language: language)
      return main.items[0].submenu?.items.first { $0.action == action }?.title
    }
    func editMenuTitle(_ language: Language) -> String? {
      MainMenu.build(appName: "Orbe", language: language).items[1].submenu?.title
    }
    XCTAssertEqual(title(#selector(NSApplication.hide(_:)), .ja), "画面を閉じる")
    XCTAssertEqual(title(#selector(NSApplication.hide(_:)), .en), "Close Window")
    XCTAssertEqual(title(#selector(NSApplication.terminate(_:)), .ja), "すべて終了")
    XCTAssertEqual(title(#selector(NSApplication.terminate(_:)), .en), "Quit All")
    XCTAssertEqual(editMenuTitle(.ja), "編集")
    XCTAssertEqual(editMenuTitle(.en), "Edit")
  }

  func testAppMenuKeyEquivalents() {
    let main = MainMenu.build(appName: "Orbe", language: .en)
    guard let appMenu = main.items[0].submenu else {
      return XCTFail("items[0] がアプリメニューでない")
    }
    let close = appMenu.items.first { $0.action == #selector(NSApplication.hide(_:)) }
    XCTAssertEqual(close?.keyEquivalent, "q", "⌘Q で画面を閉じる")
    let quitAll = appMenu.items.first { $0.action == #selector(NSApplication.terminate(_:)) }
    XCTAssertEqual(quitAll?.keyEquivalent, "", "「すべて終了」は無割当")
    guard
      let hideOthers = appMenu.items.first(where: {
        $0.action == #selector(NSApplication.hideOtherApplications(_:))
      })
    else {
      return XCTFail("Hide Others 項目が無い")
    }
    XCTAssertEqual(hideOthers.keyEquivalent, "h")
    XCTAssertEqual(hideOthers.keyEquivalentModifierMask, [.command, .option], "⌘⌥H は現状維持")
  }
}
