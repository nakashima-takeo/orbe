import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// インラインの diff の折り返し——追加の行・文脈の行・削除行のどれも本文の区画の幅で折り返し、並列は折り返さない。面を
/// 作り直しても、折り返した行の途中の段を読んでいた位置が上端に残る。壊れると、長い行の diff で右が隠れる・index が
/// 変わるたびに読んでいた段から行の頭へ跳ぶ。
extension EditorDiffTests {
  /// 語が並ぶ長い行 `count` 行（行ごとに中身を変える）。
  private func longLines(_ count: Int) -> [String] {
    (0..<count).map { line in
      "line \(line) " + (0..<40).map { "w\(line)x\($0)" }.joined(separator: " ")
    }
  }

  /// インラインは、文書の行と削除行の両方が折り返し、横の範囲を持たない。並列に替えると折り返さない。
  func testAnInlineDiffWrapsBothTheBodyAndTheRemovedLines() throws {
    let lines = longLines(6)
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    var changed = lines
    changed[2] = "rewritten " + lines[2]
    try repo.write("long.txt", changed.joined(separator: "\n") + "\n")
    let (tab, window) = tab()
    let diff = try tab.group.editor.openDiff(id("long.txt", .workingTree))
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "最初の変更区間へ送る")
    let surface = try engine(diff.newSurface)
    XCTAssertNotNil(surface.rows.wrap(ofLine: 2), "追加の行")
    XCTAssertNotNil(surface.rows.wrap(ofLine: 0), "文脈の行")
    XCTAssertNotNil(surface.rows.wrap(ofInserted: 0, inBlock: 0), "削除行")
    XCTAssertEqual(surface.scrollState().limits.maximum.x, 0, "横の範囲を持たない")
    resize(window, width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil }, "並列に替わる")
    XCTAssertNil(try engine(diff.newSurface).rows.wrapping, "並列は折り返さない")
  }

  /// 変更ファイルの一覧で次のファイルへ移っても、見せなくなる文書の面には触れない（見え方を戻すと、見えない面が全部の
  /// 行を折り返し直す）。その文書を Files で見せたときに、コードの見え方になる。
  func testMovingToAnotherDiffLeavesTheHiddenDocumentsSurfaceAlone() throws {
    for name in ["a.txt", "b.txt"] {
      try repo.write(name, longLines(6).joined(separator: "\n") + "\n")
    }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    for name in ["a.txt", "b.txt"] {
      try repo.write(name, (["changed"] + longLines(6)).joined(separator: "\n") + "\n")
    }
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    let first = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(first, "前提: 並びが届く") { $0.style(ofLine: 0) == DiffStyle.added }
    let surface = try engine(document.surface)
    surface.flush()
    let version = surface.rows.version
    let second = try tab.group.editor.openDiff(id("b.txt", .workingTree))
    XCTAssertTrue(tab.group.view.editor.diff === second, "前提: 本体は次のファイルの diff")
    XCTAssertNil(first.presented)
    XCTAssertEqual(surface.rows.version, version, "見せなくなった面の並びと折り返しに触れない")
    XCTAssertEqual(document.hunkLimit, LineDiff.gutter, "行差分の上限はガターの上限に戻る")
    tab.group.editor.show(document)
    XCTAssertEqual(surface.presentation, .code)
    XCTAssertTrue(surface.rows.isEmpty)
  }

  /// インラインのステージ済み diff で、折り返した削除行や文脈の行の途中の段を読んでいる間に index が変わって面が作り
  /// 直されても、同じ HEAD の行の同じ段が上端に残る。
  func testAStagedDiffKeepsTheSegmentBeingReadInsideAWrappedLine() throws {
    let lines = longLines(120)
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    var index = Array(lines[30..<60] + lines[90...])
    let (tab, _) = tab()
    let stage = { (text: [String]) in
      try self.repo.write("long.txt", text.joined(separator: "\n") + "\n")
      XCTAssertTrue(self.repo.git(["add", "long.txt"]).isSuccess)
    }
    try stage(index)
    let diff = try tab.group.editor.openDiff(id("long.txt", .staged))
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "最初の変更区間へ送る")
    struct Read {
      let top: LineRow
      let change: (inout [String]) -> Void
      let expected: LineRow
      let message: String
    }
    let reads = [
      Read(
        top: LineRow(line: 30, offset: -20, segment: 2),
        change: { $0.insert(contentsOf: ["x", "y", "z"], at: 10) },
        expected: LineRow(line: 33, offset: -20, segment: 2), message: "削除行の 3 段目"),
      Read(
        top: LineRow(line: 13, segment: 1), change: { $0[40] = "below" },
        expected: LineRow(line: 13, segment: 1), message: "文脈の行の 2 段目"),
    ]
    for read in reads {
      let (top, expected, message) = (read.top, read.expected, read.message)
      let before = try engine(diff.newSurface)
      XCTAssertNotNil(before.rows.wrap(of: top), "前提: \(message) は折り返す")
      before.scroll(to: before.position(ofLineRow: top))
      before.flush()
      XCTAssertEqual(before.lineRow(of: before.viewport.top), top, "前提: \(message) を読む")
      read.change(&index)
      try stage(index)
      pumpMain(until: { diff.newSurface !== before && diff.carried == nil }, "\(message): 面が作り直される")
      let after = try engine(diff.newSurface)
      after.flush()
      XCTAssertEqual(after.lineRow(of: after.viewport.top), expected, "\(message): 同じ段が上端に残る")
    }
  }
}
