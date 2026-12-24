import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  /// diff で読んでいた所——折り返した長い段落の途中——は、「ファイルを開く」で出た整形表示の上端に来て、整形表示で読んだ所は、
  /// 戻った diff の上端に来る。壊れると、レビューの途中で文書を整形表示で読むたびに、両方で読んでいた所を探し直す。
  func testTheDiffAndTheRenderedFormShareTheReadingPosition() throws {
    let paragraph = (1...600).map { String(format: "語%04d", $0) }.joined(separator: " ")
    try repo.write("a.md", "# 見出し\n\n\(paragraph)\n\n終わり\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("a.md", "# 見出し\n\n足した段落\n\n\(paragraph)\n\n終わり\n")
    let hosted = try hostRendered(root: repo.root)
    let (pane, session, view) = (hosted.pane, hosted.session, hosted.view)
    let diff = try session.openDiff(id("a.md", .workingTree))
    session.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    waitRows(diff, "足した段落が追加に出る") { $0.style(ofLine: 2) == DiffStyle.added }
    pumpMain(until: { diff.placement == .placed }, "前提: 最初の変更へスクロールし終える")
    openAllFolds(diff)
    let text = try XCTUnwrap(diff.document).text
    let surface = try engine(diff.newSurface)
    surface.scroll(to: "語0200", in: text)
    XCTAssertEqual(surface.rowsBelowTop(of: "語0200", in: text), 0, "前提: diff で語 200 を読む")

    pane.headerDidPress(diff.id, .openFile)
    hosted.waitShown()
    let top = try XCTUnwrap(view.top(of: "語0200"))
    XCTAssertEqual(top / (try view.lineHeight()), 0, accuracy: 2)

    try hosted.scroll(to: "語0350")
    session.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    pumpMain(until: { diff.isCaughtUp && diff.carried == nil }, "前提: 戻った diff の並びが出る")
    let rows = try XCTUnwrap(surface.rowsBelowTop(of: "語0350", in: text))
    XCTAssertEqual(rows, 0, accuracy: 2)
  }
}
