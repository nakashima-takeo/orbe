import AppKit
import XCTest

@testable import Orbe

extension GroupFacesTests {
  @discardableResult
  private func hosted(_ tab: LoneTab) -> NSWindow {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = tab.faces.view
    tab.faces.view.show(.editor, animated: false)
    window.makeFirstResponder(tab.faces.view.editor)
    return holdUntilTestEnds(window)
  }

  func testEditorPaneForwardsTabLevelKeysAsWindowCommands() {
    let tab = LoneTab(cwd: "/tmp")
    var received: [WindowCommand] = []
    tab.faces.onWindowCommand = { received.append($0) }
    hosted(tab)
    let pane = tab.faces.view.editor

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("w")))
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("}", [.command, .shift])))

    XCTAssertEqual(received, [.closeTab, .nextTab])
  }

  func testEditorPaneArbitratesKeysSharedByEveryFace() {
    let tab = LoneTab(cwd: "/tmp")
    var received: [WindowCommand] = []
    tab.faces.onWindowCommand = { received.append($0) }
    hosted(tab)
    let pane = tab.faces.view.editor

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("f")), "⌘F は面が取る（端末へ届かない）")
    XCTAssertNil(pane.findField.model, "空状態の ⌘F は何も起きない")
    for key in ["+", "=", "-", "0"] {
      XCTAssertTrue(pane.performKeyEquivalent(with: .key(key)), "⌘\(key) は消費")
    }
    XCTAssertFalse(
      pane.performKeyEquivalent(
        with: .key(String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!))),
      "⌘↑ は各面共通のキー＝テキスト面へ流す")
    XCTAssertFalse(pane.performKeyEquivalent(with: .key("a", [])), "通常キーは先取りしない")

    XCTAssertEqual(received, [], "window コマンドにはならない")
  }

  func testCommandFOnTheTerminalOpensTheScrollbackSearchNotTheEditorSearch() throws {
    let tab = LoneTab(cwd: "/tmp")
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: false)
    holdUntilTestEnds(window)
    window.contentView = tab.faces.view
    window.makeFirstResponder(tab.terminal.surfaceView)

    tab.terminal.surfaceView.keyDown(with: .key("f"))

    XCTAssertNotNil(tab.terminal.surfaceView.searchBar)
    XCTAssertNil(tab.faces.view.editor.findField.model)
  }

  func testEditorPaneIgnoresKeysWhenNotFocused() {
    let tab = LoneTab(cwd: "/tmp")
    var received: [WindowCommand] = []
    tab.faces.onWindowCommand = { received.append($0) }
    let window = hosted(tab)
    window.makeFirstResponder(nil)

    XCTAssertFalse(tab.faces.view.editor.performKeyEquivalent(with: .key("e")))
    XCTAssertEqual(received, [])
  }
}
