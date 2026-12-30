import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorBodyMenuTests: OrbeTestCase {
  @MainActor
  private struct Hosted {
    let faces: GroupFaces
    let document: EditorDocument
    let surface: MetalTextSurface
    var pane: EditorPaneView { faces.view.editor }
  }

  private func open(_ file: URL, in faces: GroupFaces) throws -> Hosted {
    faces.editor.selectScreen(.files)
    let document = try faces.editor.open(file, as: .pinned)
    faces.view.layoutSubtreeIfNeeded()
    catchUp(document)
    let surface = try engine(document)
    let board = NSPasteboard(name: .init("orbe-test-\(UUID().uuidString)"))
    board.setString("x", forType: .string)
    addTeardownBlock { board.releaseGlobally() }
    surface.placed.view.pasteboard = board
    return Hosted(faces: faces, document: document, surface: surface)
  }

  private func editor(at root: String) -> LoneTab {
    let tab = LoneTab(cwd: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    hostEditor(tab, width: 900)
    showInJapanese(tab.faces.view.editor)
    return tab
  }

  private func host(_ text: String) throws -> Hosted {
    try open(try caseFile("a.txt", text), in: editor(at: TestScratch.caseDir.path).faces)
  }

  private func rightClick(
    _ hosted: Hosted, row: Int, column: CGFloat?,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> NSMenu {
    let surface = hosted.surface
    let config = surface.config
    let point = CGPoint(
      x: column.map { surface.surfaceLayout.text.minX + ($0 + 0.5) * config.cell } ?? 8,
      y: config.topInset + (CGFloat(row) + 0.5) * config.lineHeight)
    let view = surface.placed.view
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1), file: file, line: line)
    return try XCTUnwrap(view.menu(for: event), "メニューが出る", file: file, line: line)
  }

  private func disabled(_ menu: NSMenu) -> [String] {
    menu.items.filter { !$0.isSeparatorItem && !$0.isEnabled }.map(\.title)
  }

  private var editing: [String] { [.menuCut, .menuCopy, .menuPaste].map(title) }
  private var references: [String] {
    [.editorMenuEnterReferenceInTerminal, .editorMenuCopyPathWithLine].map(title)
  }

  func testSearchItemsFollowTheWordAndTheSelection() throws {
    let hosted = try host("let value = 1\n\nlet other = 2\n")

    let word = try rightClick(hosted, row: 0, column: 5)
    XCTAssertEqual(
      groups(word),
      [
        editing, [.editorMenuFindInFile, .editorMenuSelectAllOccurrences].map(title), references,
      ], "語の上")
    XCTAssertEqual(disabled(word), [.menuCut, .menuCopy].map(title))

    hosted.surface.selectedRange = NSRange(location: 4, length: 5)
    let selection = try rightClick(hosted, row: 0, column: 5)
    XCTAssertEqual(
      groups(selection),
      [
        editing,
        [.editorMenuFindInFile, .editorMenuFindInProject, .editorMenuSelectAllOccurrences]
          .map(title),
        references,
      ], "1 行以内の選択")
    XCTAssertEqual(disabled(selection), [])

    hosted.surface.selectedRange = NSRange(location: 4, length: 14)
    XCTAssertEqual(
      groups(try rightClick(hosted, row: 0, column: 5)), [editing, references], "複数行の選択")

    hosted.surface.selectedRange = NSRange(location: 0, length: 0)
    hosted.surface.placed.view.pasteboard.clearContents()
    let blank = try rightClick(hosted, row: 1, column: 0)
    XCTAssertEqual(groups(blank), [editing, references], "語の無い所")
    XCTAssertEqual(disabled(blank), editing)
  }

  func testLinksAndLineNumbersReplaceTheSearchItems() throws {
    let hosted = try host("value https://a.b/c")
    XCTAssertEqual(
      groups(try rightClick(hosted, row: 0, column: 9)),
      [[.linkOpen, .linkCopy].map(title), editing, references], "リンクの上")
    let number = try rightClick(hosted, row: 0, column: nil)
    XCTAssertEqual(groups(number), [editing, references], "行番号の上")
    XCTAssertEqual(disabled(number), [], "押した行が選ばれている")
  }

  func testTheTerminalReferenceIsNotOfferedOverAHarness() throws {
    let hosted = try host("value\n")
    hosted.pane.underlayKind = .harness
    XCTAssertEqual(
      groups(try rightClick(hosted, row: 0, column: nil)),
      [editing, [title(.editorMenuCopyPathWithLine)]])
  }

  func testTheCopiedReferenceNamesThePressedOrSelectedLines() throws {
    let repo = try TempGitRepo()
    try repo.write("src/a b.txt", "1\n2\n3\n4\n")
    let tab = editor(at: repo.root)
    let hosted = try open(repo.url("src/a b.txt"), in: tab.faces)
    func copied(_ hosted: Hosted, row: Int, column: CGFloat?) throws -> String? {
      try choose(
        .editorMenuCopyPathWithLine, in: try rightClick(hosted, row: row, column: column))
      return AppPasteboard.current.string(forType: .string)
    }

    XCTAssertEqual(try copied(hosted, row: 2, column: 0), "src/a b.txt:3", "押した字の行")
    hosted.surface.selectedRange = NSRange(location: 0, length: 4)
    XCTAssertEqual(try copied(hosted, row: 1, column: 0), "src/a b.txt:1-2", "選択の行")
    XCTAssertEqual(try copied(hosted, row: 3, column: nil), "src/a b.txt:4", "押した番号の行")

    let outside = try open(try caseFile("outside.txt", "1\n"), in: tab.faces)
    XCTAssertEqual(
      try copied(outside, row: 0, column: 0), outside.document.url.path + ":1", "根の外")
  }

  func testADisguisedLinkIsNotOpenedAndIsCopiedVisibly() throws {
    let hosted = try host("file://other/missing/a\u{200B}b#L10-L20\n")
    try choose(.linkOpen, in: try rightClick(hosted, row: 0, column: 3))
    let window = try XCTUnwrap(hosted.pane.window)
    let sheet = try XCTUnwrap(window.attachedSheet, "開かない理由を示す")
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)

    try choose(.linkCopy, in: try rightClick(hosted, row: 0, column: 3))
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), "file://other/missing/a\\u{200B}b#L10-L20")
  }

  func testFindInFileSearchesThePressedWord() throws {
    let hosted = try host("この関数は設定ファイルを読み込んでから、端末へ渡す。\n")
    let menu = try rightClick(hosted, row: 0, column: 16)
    try choose(.editorMenuFindInFile, in: menu)
    XCTAssertEqual(hosted.pane.search.needle, "ファイル")

    try choose(.editorMenuSelectAllOccurrences, in: menu)
    XCTAssertEqual(hosted.document.text.substring(hosted.surface.selectedRange), "ファイル")
  }

  func testOpenDiffShowsTheSideThatHoldsTheChange() throws {
    let repo = try TempGitRepo()
    try repo.write("staged.txt", "s\n")
    try repo.write("both.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("both.txt", "again\n")
    let tab = editor(at: repo.root)
    let pane = tab.faces.view.editor
    pumpMain(until: { pane.tree.status != nil }, "git の状態が届く")

    let cases: [(path: String, kind: EditorDiff.Kind)] = [
      ("both.txt", .workingTree), ("staged.txt", .staged),
    ]
    for (path, kind) in cases {
      let hosted = try open(repo.url(path), in: tab.faces)
      let menu = try rightClick(hosted, row: 0, column: nil)
      XCTAssertEqual(groups(menu), [editing, references + [title(.editorMenuOpenDiff)]], path)
      try choose(.editorMenuOpenDiff, in: menu)
      XCTAssertEqual(
        pane.diff?.id, EditorDiff.Key(root: repo.root, path: path, kind: kind), path)
      XCTAssertEqual(tab.faces.editor.screen, .changes, path)
    }

    let unchanged = try open(repo.url("a.txt"), in: tab.faces)
    XCTAssertEqual(groups(try rightClick(unchanged, row: 0, column: nil)), [editing, references])
  }

  func testEnteringTheReferencePastesItIntoTheTerminalBelow() throws {
    let repo = try TempGitRepo()
    try repo.write("src/a.txt", "1\n2\n3\n4\n")
    try repo.write("docs/spec/b.txt", "b\n")
    let dump = try dump(.paste)
    let tab = dump.tab
    let faces = dump.controller.faces(of: tab.group)
    let terminal = try XCTUnwrap(tab.surface)
    tab.report(.pwd(repo.root + "/docs/spec"))
    dump.controller.showInEditor(tab)
    dump.controller.window.contentView?.layoutSubtreeIfNeeded()
    let hosted = try open(repo.url("src/a.txt"), in: faces)

    hosted.surface.selectedRange = NSRange(location: 2, length: 4)
    try choose(
      .editorMenuEnterReferenceInTerminal, in: try rightClick(hosted, row: 1, column: 0))
    XCTAssertFalse(faces.view.isEditorOpen)
    XCTAssertTrue(dump.controller.window.firstResponder === terminal)
    func pasted(_ text: String) -> String { "\u{1b}[200~\(text)\u{1b}[201~" }
    let reference = pasted("../../src/a.txt:2-3 ")
    XCTAssertEqual(dump.next(bytes: reference.utf8.count), TtyDumpTab.hex(reference))

    tab.terminalBody!.terminal.paste("x")
    let marker = pasted("x")
    XCTAssertEqual(
      dump.next(bytes: marker.utf8.count), TtyDumpTab.hex(marker), "参照と目印の間に ↵ は無い")
  }
}
