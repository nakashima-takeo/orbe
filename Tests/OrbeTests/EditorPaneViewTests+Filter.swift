import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class EditorPaneViewFilterTests: OrbeTestCase {
  private struct Hosted {
    let tab: WorkspaceTab
    let window: NSWindow
    let body: NSResponder
    @MainActor var pane: EditorPaneView { tab.group.view.editor }
    @MainActor var tree: FileTree { pane.tree }
  }

  private func host() throws -> Hosted {
    let a = try caseFile("a.txt", "a")
    _ = try caseFile("readme.md", "r")
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let window = hostEditor(tab, width: 900)
    let document = try tab.group.editor.open(a, as: .pinned)
    pumpMain(
      until: { tab.group.view.editor.tree.rows.contains { $0.name == "readme.md" } }, "ファイルの行が出る")
    return Hosted(tab: tab, window: window, body: document.surface.placeView)
  }

  private func pressField(_ hosted: Hosted) throws {
    try click(
      hosted.pane,
      at: NSPoint(
        x: hosted.pane.sideHost.frame.minX + Theme.Layout.editorTreeTopPad + 40,
        y: Theme.Layout.editorBar + Theme.Layout.editorTreeTopPad + Theme.Layout.editorTreeField / 2
      ))
  }

  private func escape(in window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
  }

  private func focusIsInSidebar(_ hosted: Hosted) -> Bool {
    (hosted.window.firstResponder as? NSView)?.isDescendant(of: hosted.pane.sideHost) == true
  }

  func testPressingTheFieldDuringAnInlineInputCancelsItAndKeepsTheFocusInTheField() throws {
    let hosted = try host()
    placeOffscreen(hosted.window)
    hosted.pane.shell.createFile()
    let input = try inputField(hosted.pane, in: hosted.window)
    input.insertText("draft", replacementRange: NSRange(location: 0, length: 0))

    try pressField(hosted)
    pumpMain(until: { hosted.tree.input == nil }, "入力は取り消される")
    flush(hosted.window)

    let field = try inputField(hosted.pane, in: hosted.window)
    field.insertText("read", replacementRange: NSRange(location: 0, length: 0))
    XCTAssertEqual(hosted.tree.filter.text, "read", "打鍵は欄に入る")
  }

  func testNewFileFromTheFieldClearsTheFilterAndFocusesTheInputRow() throws {
    let hosted = try host()
    placeOffscreen(hosted.window)
    try pressField(hosted)
    try inputField(hosted.pane, in: hosted.window)
      .insertText("read", replacementRange: NSRange(location: 0, length: 0))
    pumpMain(until: { hosted.tree.filter.shown?.text == "read" }, "前提: 絞り込んでいる")

    hosted.pane.shell.createFile()
    XCTAssertEqual(hosted.tree.filter.text, "", "絞り込みが解ける")
    XCTAssertTrue(hosted.tree.rows.contains(where: \.isInput), "入力行が出る")

    let input = try inputField(hosted.pane, in: hosted.window)
    input.insertText("new.txt", replacementRange: NSRange(location: 0, length: 0))
    XCTAssertEqual(hosted.tree.input?.name, "new.txt", "打鍵は入力行に入る")
    XCTAssertEqual(hosted.tree.filter.text, "")
  }

  func testEscapeInTheFieldClearsTheTextAndThenMovesTheFocusToTheBody() throws {
    let hosted = try host()
    placeOffscreen(hosted.window)
    try pressField(hosted)
    let field = try inputField(hosted.pane, in: hosted.window)
    field.insertText("read", replacementRange: NSRange(location: 0, length: 0))

    let end = NSRange(location: field.string.utf16.count, length: 0)
    field.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: end)
    deliverKeyDown(escape(in: hosted.window), to: hosted.window)
    XCTAssertEqual(hosted.tree.filter.text, "read", "変換中の esc では絞り込みの字は消えない")
    XCTAssertTrue(field.hasMarkedText(), "欄は変換中の字に触れない")
    field.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: end)

    deliverKeyDown(escape(in: hosted.window), to: hosted.window)
    XCTAssertEqual(hosted.tree.filter.text, "", "字を消す")
    flush(hosted.window)
    XCTAssertTrue(focusIsInSidebar(hosted), "焦点は欄のまま")

    deliverKeyDown(escape(in: hosted.window), to: hosted.window)
    flush(hosted.window)
    XCTAssertTrue(hosted.window.firstResponder === hosted.body, "空の欄の esc で本文へ")
  }

  func testChangingTheRootWithTheFocusInTheFieldMovesTheFocusToTheBody() throws {
    let hosted = try host()
    placeOffscreen(hosted.window)
    try pressField(hosted)
    _ = try inputField(hosted.pane, in: hosted.window)
    let other = TestScratch.caseDir.appendingPathComponent("other-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

    hosted.pane.setRoot(other.path)

    XCTAssertTrue(hosted.window.firstResponder === hosted.body, "焦点は本体の焦点の行き先へ")
  }

  func testHidingTheExplorerMovesTheFocusFromTheFieldToTheBody() throws {
    let hosted = try host()
    placeOffscreen(hosted.window)
    let pane = hosted.pane
    func check(
      _ label: String, to body: NSResponder, hide: () -> Void, show: () -> Void
    ) throws {
      try pressField(hosted)
      _ = try inputField(pane, in: hosted.window)
      flush(hosted.window)

      hide()
      pumpMain(until: { hosted.window.firstResponder === body }, "\(label): 焦点は本体の焦点の行き先へ")

      show()
      flush(hosted.window)
    }
    try check("左の列を閉じる", to: hosted.body, hide: pane.toggleSidebar, show: pane.toggleSidebar)
    try check("画面を切り替える", to: pane) {
      pane.switchScreen(.changes)
    } show: {
      pane.switchScreen(.files)
    }
    try check("検索パネルへ替える", to: hosted.body) {
      pane.filesPanel = .search
    } show: {
      pane.filesPanel = .files
    }
  }

  func testResultsFollowFileChangesAndCatchUpWhenTheExplorerIsShownAgain() throws {
    let hosted = try host()
    let tree = hosted.tree
    tree.setFilterText("note")
    pumpMain(until: { tree.filter.shown?.text == "note" }, "前提: 結果が届く")

    _ = try caseFile("note1.txt", "1")
    pumpMain(until: { tree.rows.contains { $0.name == "note1.txt" } }, "増えたファイルが結果に出る")

    hosted.pane.toggleSidebar()
    flush(hosted.window)
    _ = try caseFile("note2.txt", "2")
    pumpMain(
      until: { tree.entries[""]?.contains { $0.name == "note2.txt" } == true },
      "前提: 閉じている間の変化がツリーに届く")
    hosted.pane.toggleSidebar()

    pumpMain(until: { tree.rows.contains { $0.name == "note2.txt" } }, "開き直すと追いつく")
  }
}
