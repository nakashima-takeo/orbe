import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension EditorTreeMenuTests {
  private func beginRename(_ hosted: Hosted, row: Int, x: CGFloat = 80) throws -> NSTextView {
    try choose(.editorMenuRename, in: try menu(hosted, row: row, x: x))
    return try inputField(hosted.pane, in: hosted.window)
  }

  private func enter(_ name: String, in field: NSTextView) {
    field.insertText(name, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
    field.keyDown(with: .key("\r", []))
  }

  private func hostRenaming(_ files: [String], rows: [String]) throws -> Hosted {
    let hosted = try host(files, rows: rows)
    hosted.tab.group.onRename = { [weak group = hosted.tab.group] move in
      group?.rename(
        URL(fileURLWithPath: move.from), to: (move.to as NSString).lastPathComponent) ?? false
    }
    return hosted
  }

  func testTheInputStartsWithTheNameSelectedWithoutItsExtension() throws {
    let rows = ["docs.v1", ".config", "a.txt", "b.tar.gz"]
    let hosted = try host(["docs.v1/a.md", ".config", "b.tar.gz"], rows: rows)
    for (row, selected) in [(0, "docs.v1"), (1, ".config"), (3, "b.tar")] {
      let field = try beginRename(hosted, row: row)
      XCTAssertEqual(hosted.names, rows)
      XCTAssertEqual(hosted.tree.rows.map(\.isInput), rows.indices.map { $0 == row })
      XCTAssertEqual(field.string, rows[row])
      XCTAssertEqual(
        (field.string as NSString).substring(with: field.selectedRange()), selected)
      hosted.tree.cancelInput()
    }
  }

  func testRenamingAFolderKeepsWhatIsOpenAndSelected() throws {
    let hosted = try hostRenaming(["docs/sub/x.md", "docs/z.md"], rows: ["docs", "a.txt"])
    hosted.tree.reveal(hosted.repo.url("docs/sub/x.md"))
    hosted.tree.reveal(hosted.repo.url("a.txt"))
    XCTAssertEqual(hosted.names, ["docs", "  sub", "    x.md", "  z.md", "a.txt"], "前提")

    enter("guide", in: try beginRename(hosted, row: 0))
    XCTAssertEqual(hosted.names, ["guide", "  sub", "    x.md", "  z.md", "a.txt"])
    XCTAssertEqual(hosted.tree.selected, "a.txt")

    hosted.tree.reveal(hosted.repo.url("guide/sub/x.md"))
    enter("part", in: try beginRename(hosted, row: 1))
    XCTAssertEqual(hosted.names, ["guide", "  part", "    x.md", "  z.md", "a.txt"])
    XCTAssertEqual(hosted.tree.selected, "guide/part/x.md")
    guard case .file(let url, _, _) = hosted.tree.rows[2].kind else { return XCTFail("ファイルの行") }
    XCTAssertEqual(url.resolvingSymlinksInPath(), hosted.repo.url("guide/part/x.md"))
    XCTAssertTrue(hosted.tab.group.editor.documents.isEmpty)
  }

  func testAFolderInTheMiddleOfAChainIsRenamed() throws {
    let hosted = try hostRenaming(
      ["guide/spec/editor/shell.md"], rows: ["guide/spec/editor", "a.txt"])
    let chain = ChainMetrics(["guide", "spec", "editor"])
    let spec = ChainMetrics.left + chain.width(0) + chain.slash + chain.width(1) / 2
    let field = try beginRename(hosted, row: 0, x: spec)
    XCTAssertEqual(field.string, "spec")
    enter("rules", in: field)
    XCTAssertEqual(hosted.names, ["guide/rules/editor", "a.txt"])
    XCTAssertTrue(isFile("guide/rules/editor/shell.md", hosted))
  }

  func testReturnStaysOnANameThatCannotBeUsed() throws {
    let rows = [" c.txt", "a.txt", "b.txt"]
    let hosted = try hostRenaming([" c.txt", "b.txt"], rows: rows)
    let field = try beginRename(hosted, row: 0)
    for name in ["b.txt", " ", "x/y"] {
      enter(name, in: field)
      XCTAssertEqual(hosted.tree.input?.name, name)
    }
    enter(" c.txt", in: field)
    XCTAssertNil(hosted.tree.input)
    XCTAssertEqual(hosted.names, rows)
    XCTAssertTrue(isFile(" c.txt", hosted))
    XCTAssertTrue(isFile("b.txt", hosted))
  }

  func testTheInputEndsWhenItsItemDisappears() throws {
    let hosted = try host(["b.txt"], rows: ["a.txt", "b.txt"])
    _ = try beginRename(hosted, row: 1)
    try FileManager.default.removeItem(at: hosted.repo.url("b.txt"))
    pumpMain(until: { hosted.tree.input == nil }, "入力が終わる")
    XCTAssertEqual(hosted.names, ["a.txt"])
  }

  func testAFolderRenamedOnlyInCaseKeepsTheGitStateOfItsFiles() throws {
    try requireCaseInsensitiveVolume()
    let hosted = try hostRenaming(["docs/a.md"], rows: ["docs", "a.txt"])
    XCTAssertTrue(hosted.repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(hosted.repo.git(["commit", "-qm", "docs"]).isSuccess)
    try hosted.repo.write("docs/a.md", "x\nchanged\n")
    hosted.tree.toggle("docs")
    pumpMain(
      until: { hosted.tree.status?.entries["docs/a.md"]?.unstaged == .modified }, "変更が届く")

    enter("Docs", in: try beginRename(hosted, row: 0))
    XCTAssertEqual(hosted.names, ["Docs", "  a.md", "a.txt"])
    guard case .file(_, let badge, _) = hosted.tree.rows[1].kind else {
      return XCTFail("ファイルの行")
    }
    XCTAssertEqual(badge, .modified)

    let document = try hosted.tab.group.editor.open(hosted.repo.url("Docs/a.md"), as: .pinned)
    pumpMain(until: { document.baseline == "x\n" }, "index の版が届く")

    try choose(.editorMenuOpenDiff, in: try menu(hosted, row: 1))
    let diff = try XCTUnwrap(hosted.pane.diff)
    pumpMain(until: { diff.content == .ready }, "差分が届く")
    XCTAssertTrue(diff.document === document)
  }
}
