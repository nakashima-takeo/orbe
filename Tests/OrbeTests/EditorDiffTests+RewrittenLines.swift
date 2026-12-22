import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// インラインの diff で、書き換えた行を 1 行で見せる並びが、面と編集に追従する。壊れると、書き換えた行が 2 行に分かれたまま出る・
/// 打つたびに下の行が上下に動く・消えた字が前の内容のまま残る・まとまった行をステージしても古い行が index に残る。
extension EditorDiffTests {
  private func style(_ diff: EditorDiff, ofLine line: Int) throws -> Int? {
    try engine(diff.newSurface).rows.style(ofLine: line)
  }

  /// 行 `line` の、消えた字の並びと増えた字の並び。
  func changes(_ diff: EditorDiff, ofLine line: Int) throws -> [[String]] {
    let surface = try engine(diff.newSurface)
    let (rows, text) = (surface.rows, try XCTUnwrap(diff.document).text)
    let units = { (text: TextRope, line: Int, columns: Range<Int>) in
      let start = text.contentRange(ofRow: line).location
      return text.substring(
        NSRange(location: start + columns.lowerBound, length: columns.count))
    }
    let old = try XCTUnwrap(diff.old).text
    let removed = rows.insertedCharacters.characters.inserted(into: line, of: nil)
    return [
      (removed?.spans ?? []).map { units(old, removed?.row.sourceLine ?? 0, $0.text) }
        .filter { !$0.isEmpty },
      surface.characters.spans(ofLine: line).map { units(text, line, $0.columns) }
        .filter { !$0.isEmpty },
    ]
  }

  /// 書き換えた行は、旧・新の番号と ± を持つ 1 行になり、消えた字と増えた字を持つ。書き換えていない行を打つと、その行は
  /// 1 行のまま変更の行になる——打つ前も、裏の結果が届いた後も、下の行の位置は変わらない。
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
    let (opened, end) = (height(), "let a = 2\nlet b = 1".utf16.count)
    for count in 1...2 {
      surface.selectedRange = NSRange(location: end + count - 1, length: 0)
      surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: ";")
      XCTAssertEqual(height(), opened)
      XCTAssertTrue(document.waitUntilCaughtUp())
      XCTAssertEqual(try style(diff, ofLine: 1), DiffStyle.modified)
      XCTAssertEqual(removedLines(surface.rows), [])
      XCTAssertEqual(height(), opened)
      XCTAssertEqual(try changes(diff, ofLine: 1), [[], [String(repeating: ";", count: count)]])
    }
  }

  /// 並列で片側だけ選んだ行は、インラインへ移ると、対の両側の選択になる。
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

  /// まとまった行だけをステージすると、index のその行が新しい行に入れ替わり、ほかの変更は残る。ステージした行を続けて
  /// 書き換えると、上段と下段のそれぞれが 1 行になる。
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
  }
}
