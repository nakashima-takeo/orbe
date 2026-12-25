import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private func style(_ diff: EditorDiff, ofLine line: Int) throws -> Int? {
    try engine(diff.newSurface).rows.style(ofLine: line)
  }

  func changes(_ diff: EditorDiff, ofLine line: Int, of source: Int? = nil) throws -> [[String]] {
    let surface = try engine(diff.newSurface)
    let sources = [diff.old, diff.middle].map { $0?.text }
    let own = source.map { sources[$0] } ?? diff.document?.text ?? diff.newRevision?.text
    let piece = { (text: TextRope?, line: Int, columns: Range<Int>, style: Int) in
      let text = try XCTUnwrap(text)
      let start = text.contentRange(ofRow: line).location
      return (
        style: style,
        text: text.substring(
          NSRange(location: start + columns.lowerBound, length: columns.count))
      )
    }
    let spans =
      source.map { surface.characters.spans(ofSource: $0, line: line) }
      ?? surface.characters.spans(ofLine: line)
    var pieces = try spans.map { try piece(own, line, $0.columns, $0.style) }
    if let inserted = surface.rows.insertedCharacters.characters.inserted(into: line, of: source) {
      let (from, row) = (sources[inserted.row.source], inserted.row.sourceLine)
      pieces += try inserted.spans.map { try piece(from, row, $0.text, $0.style) }
    }
    return [DiffStyle.removedCharacters, DiffStyle.addedCharacters].map { style in
      pieces.filter { $0.style == style && !$0.text.isEmpty }.map(\.text)
    }
  }

  func testARewrittenLineStaysOnOneRowWhileTyping() throws {
    try repo.write("a.txt", "let a = 1\nlet b = 1\nlet c = 1\nlast\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "base"]).isSuccess)
    try repo.write("a.txt", "let a = 2\nlet b = 1\nlet c = 1\nlast\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更の行が出る") { $0.style(ofLine: 0) == DiffStyle.modified }
    let surface = try engine(diff.newSurface)
    XCTAssertEqual(removedLines(surface.rows), [])
    XCTAssertEqual(surface.rows.otherNumber(ofLine: 0), 1)
    XCTAssertEqual(try changes(diff, ofLine: 0), [["1"], ["2"]])

    let document = try XCTUnwrap(diff.document)
    let height = { surface.rows.lastUnit(lineCount: document.text.lineCount) }
    let (opened, start) = (height(), "let a = 2\n".utf16.count)
    for (column, typed, added) in [(9, ";", [";"]), (10, ";", [";;"]), (3, "!", ["!", ";;"])] {
      surface.selectedRange = NSRange(location: start + column, length: 0)
      surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: typed)
      XCTAssertEqual(height(), opened)
      XCTAssertTrue(document.waitUntilCaughtUp())
      XCTAssertEqual(try style(diff, ofLine: 1), DiffStyle.modified)
      XCTAssertEqual(removedLines(surface.rows), [])
      XCTAssertEqual(height(), opened)
      XCTAssertEqual(try changes(diff, ofLine: 1), [[], added])
    }
  }

  func testARewrittenLineSplitsOnceItNoLongerResemblesTheOriginal() throws {
    try repo.write("a.txt", "let a = 1\nlast\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "base"]).isSuccess)
    try repo.write("a.txt", "let a = 2\nlast\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更の行が出る") { $0.style(ofLine: 0) == DiffStyle.modified }
    let surface = try engine(diff.newSurface)
    let document = try XCTUnwrap(diff.document)

    surface.selectedRange = NSRange(location: 0, length: "let a = 2".utf16.count)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "#")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(removedLines(surface.rows), [0])
    XCTAssertEqual(try style(diff, ofLine: 0), DiffStyle.added)

    try XCTUnwrap(surface.placeView.undoManager).undo()
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(removedLines(surface.rows), [])
    XCTAssertEqual(try style(diff, ofLine: 0), DiffStyle.modified)
    XCTAssertEqual(try changes(diff, ofLine: 0), [["1"], ["2"]])
  }

  func testDiffsBetweenRevisionsJoinRewrittenLines() throws {
    try repo.write("a.txt", "let a = 1\nlast\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "base"]).isSuccess)
    let base = repo.head()
    try repo.write("a.txt", "let a = 2\nlast\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let assertJoined = { (kind: EditorDiff.Kind, style: Int) in
      let diff = try EditorDiff(
        id: self.id("a.txt", kind),
        documents: EditorDiff.Documents(
          open: { _ in preconditionFailure("版どうしの diff は文書を開かない") }, switched: { _ in }),
        surfaces: surfaces)
      defer { diff.dismiss() }
      diff.present(.inline)
      self.waitRows(diff, "変更の行が出る") { $0.style(ofLine: 0) == style }
      let rows = try self.engine(diff.newSurface).rows
      XCTAssertEqual(self.removedLines(rows), [])
      XCTAssertEqual(rows.otherNumber(ofLine: 0), 1)
      XCTAssertEqual(try self.changes(diff, ofLine: 0), [["1"], ["2"]])
    }
    try assertJoined(.staged, DiffStyle.stagedModified)
    XCTAssertTrue(repo.git(["commit", "-qm", "next"]).isSuccess)
    let commit = EditorDiff.CommitDiff(
      oid: repo.head(), parent: base, originalPath: nil, origin: .changes)
    try assertJoined(.commit(commit), DiffStyle.modified)
  }

  func testARewrittenLineIsNotFoldedAndIsShownOnOpening() throws {
    var lines = (0..<200).map { "let line\($0) = 1" }
    let write = { try self.repo.write("long.txt", lines.joined(separator: "\n") + "\n") }
    try write()
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    let (tab, _) = tab()
    let assertShown = { (kind: EditorDiff.Kind, rewritten: Int, folds: [Range<Int>]) in
      let diff = try tab.group.editor.openDiff(self.id("long.txt", kind))
      self.waitRows(diff, "変更の行が出る") { $0.style(ofLine: rewritten) == DiffStyle.modified }
      pumpMain(until: { diff.placement == .placed }, "位置を決める")
      let surface = try self.engine(diff.newSurface)
      XCTAssertEqual((0..<surface.rows.foldCount).map(surface.rows.fold), folds)
      XCTAssertTrue(self.shows(surface, line: 80), "最初の変更が見える")
    }
    lines[80] = "let line80 = 2"
    try write()
    try assertShown(.workingTree, 80, [0..<77, 84..<201])
    XCTAssertTrue(repo.git(["add", "long.txt"]).isSuccess)
    lines[120] = "let line120 = 2"
    try write()
    try assertShown(.allChanges, 120, [0..<77, 84..<117, 124..<201])
  }

  func testNarrowingTheBodyWidensTheSelectionToWholePairs() throws {
    try repo.write("a.txt", "let a = 1\nlet b = 1\nlast\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "base"]).isSuccess)
    try repo.write("a.txt", "let a = 2\nlet b = 1\nlast\n")
    let (tab, window) = tab(width: Self.sideWidth)
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    pumpMain(until: { diff.presented == .side && diff.oldSurface != nil }, "並列")
    let list = try XCTUnwrap(tab.group.view.editor.diffList)
    diff.surface(
      try engine(diff.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(list.lineSelection?.oldLines, [])
    resize(window, width: 900)
    pumpMain(until: { diff.presented == .inline && diff.shownSurfaces.count == 1 }, "インライン")
    XCTAssertEqual(list.lineSelection?.oldLines, [0])
    XCTAssertEqual(list.lineSelection?.newLines, [0])
    XCTAssertEqual(list.lineSelection?.count, 1)
  }

  func testStagingARewrittenLineReplacesTheLineInTheIndex() throws {
    try repo.write("a.txt", "let a = 1\nlet b = 1\nlast\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "base"]).isSuccess)
    try repo.write("a.txt", "let a = 2\nlet b = 2\nlast\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .allChanges))
    waitRows(diff, "変更の行が出る") { $0.style(ofLine: 1) == DiffStyle.modified }
    let list = try XCTUnwrap(tab.group.view.editor.diffList)
    let surface = try engine(diff.newSurface)
    diff.surface(
      surface,
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    list.performSelectedAction(.stage)
    pumpMain(
      until: {
        self.repo.git(["show", ":a.txt"]).stdoutText == "let a = 2\nlet b = 1\nlast\n"
          && diff.isCaughtUp && surface.rows.style(ofLine: 0) == DiffStyle.stagedModified
      }, "選んだ行だけが index で入れ替わる")

    try repo.write("a.txt", "let a = 3\nlet b = 2\nlast\n")
    let document = try XCTUnwrap(diff.document)
    document.reconcileWithDisk()
    waitRows(diff, "下段が 1 行になる") { $0.style(ofLine: 0) == DiffStyle.stepUnstagedModified }
    let inserted = surface.rows.contents.flatMap { content -> [InsertedLine] in
      if case .lines(let lines) = content { lines } else { [] }
    }
    XCTAssertEqual(
      inserted.map(\.style), [DiffStyle.stepStagedModified, DiffStyle.stepStagedContext])
    XCTAssertEqual(inserted.map(\.source), [0, 0], "上段は HEAD の行")
    XCTAssertEqual(try changes(diff, ofLine: 0, of: 0), [["1"], ["2"]], "上段は HEAD → index")
    XCTAssertEqual(try changes(diff, ofLine: 0), [["2"], ["3"]], "下段は index → 作業ツリー")
  }
}
