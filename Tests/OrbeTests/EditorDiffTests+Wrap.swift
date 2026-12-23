import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff の折り返し——インラインは、追加の行・文脈の行・削除行のどれも本文の区画の幅で折り返す。並列は、左右の面が
/// それぞれの幅で折り返し、対の行の高さが揃う。面を作り直しても、折り返した行の途中の段を読んでいた位置が上端に残る。
/// 次のファイルの diff へ移っても、見せなくなる文書の面には触れない。壊れると、長い行の diff で右が隠れる・並列の左右の
/// 行がずれる・index が変わるたびに読んでいた段から行の頭へ跳ぶ・変更ファイルの一覧で次のファイルへ移るたびに、前の
/// ファイルの面が全部の行を折り返し直して待たされる。
extension EditorDiffTests {
  /// 語が並ぶ長い行 `count` 行（行ごとに中身を変える）。
  private func longLines(_ count: Int) -> [String] {
    (0..<count).map { line in
      "line \(line) " + (0..<40).map { "w\(line)x\($0)" }.joined(separator: " ")
    }
  }

  /// インラインは、文書の行と削除行の両方が折り返し、横の範囲を持たない。並列に替えると、左右の面がそれぞれの幅で
  /// 折り返し、対の行の上端が左右で揃い、片側にしか無い行の反対側の詰め物は、その行と同じ高さになる。
  func testADiffWrapsInlineAndAlignsThePairsSideBySide() throws {
    let lines = longLines(6)
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    var changed = lines
    changed[2] = "rewritten " + lines[2] + " " + lines[2]
    try repo.write("long.txt", changed.joined(separator: "\n") + "\n")
    let (tab, window) = tab()
    let diff = try tab.group.editor.openDiff(id("long.txt", .workingTree))
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "最初の変更区間へ送る")
    let surface = try engine(diff.newSurface)
    XCTAssertNotNil(surface.rows.wrap(ofLine: 2), "追加の行")
    XCTAssertNotNil(surface.rows.wrap(ofLine: 0), "文脈の行")
    XCTAssertNotNil(surface.rows.wrap(ofInserted: 0, inBlock: 0), "削除行")
    XCTAssertEqual(surface.scrollState().limits.maximum.x, 0, "横の範囲を持たない")
    try repo.write("long.txt", (changed + ["added " + lines[0]]).joined(separator: "\n") + "\n")
    waitRows(diff, "前提: 足した行が並びに入る") { $0.style(ofLine: 6) == DiffStyle.added }
    resize(window, width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil }, "並列に替わる")
    let (left, right) = (try engine(diff.oldSurface), try engine(diff.newSurface))
    right.flush()
    XCTAssertEqual(left.material.read().rows.version, left.rows.version, "作った左の面の並びが、描く材料に出る")
    for side in [left, right] {
      XCTAssertNotNil(side.rows.wrap(ofLine: 0), "並列も折り返す")
      XCTAssertEqual(side.scrollState().limits.maximum.x, 0, "横の範囲を持たない")
    }
    XCTAssertGreaterThan(
      right.rows.segments(ofLine: 2), left.rows.segments(ofLine: 2), "前提: 書き換えた行は、右の方が段が多い")
    XCTAssertEqual(left.rows.height(ofLine: 2), right.rows.segments(ofLine: 2), "左の行は、右の行の高さ")
    for line in 0...5 {
      XCTAssertEqual(left.rows.unit(ofLine: line), right.rows.unit(ofLine: line), "行 \(line) の上端")
    }
    XCTAssertEqual(left.rows.unit(ofBlock: 0), right.rows.unit(ofLine: 6), "詰め物の上端は、足した行の上端")
    XCTAssertEqual(left.rows.unit(ofLine: 6), right.rows.unit(ofLine: 7), "詰め物の下の行")
    XCTAssertEqual(
      left.rows.height(ofInserted: 0, inBlock: 0), right.rows.segments(ofLine: 6), "詰め物は、足した行の高さ")
  }

  /// 折り返した行の途中の段を読んでいれば、diff を見て Files へ戻っても、Files で読み直して diff へ戻っても、同じ字の段が
  /// 上端に来る。
  func testTheSegmentBeingReadSurvivesTheTripBetweenFilesAndTheDiff() throws {
    let lines = longLines(60)
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    var changed = lines
    changed[50] = "changed"
    try repo.write("long.txt", changed.joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    let (editor, pane) = (tab.group.editor, tab.group.view.editor)
    let document = try editor.open(repo.url("long.txt"), as: .pinned)
    editor.show(document)
    pane.layoutSubtreeIfNeeded()
    pumpMain(until: { document.hunksBase != nil }, "前提: 行差分が揃い、diff が開いてすぐに面を借りる")
    let surface = try engine(document.surface)
    func read(line: Int) {
      surface.scroll(to: RowPosition(line: line, offset: 2))
      surface.flush()
      XCTAssertEqual(
        surface.viewport.top, RowPosition(line: line, offset: 2), "前提: 折り返した行の 3 段目を読む")
    }

    read(line: 20)
    let list = try openList(tab, ["long.txt"])
    XCTAssertTrue(
      list.diff(of: id("long.txt", .workingTree))?.newSurface === surface, "前提: diff が面を借りる")
    editor.show(document)
    pane.layoutSubtreeIfNeeded()
    surface.flush()
    XCTAssertEqual(surface.viewport.top, RowPosition(line: 20, offset: 2), "Files へ戻る")

    let diff = try editor.openDiff(id("long.txt", .workingTree))
    editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    waitRows(diff, "前提: 並びが届く") { !$0.isEmpty }
    pumpMain(until: { diff.placement == .placed }, "前提: 最初の変更へスクロールし終える")
    openAllFolds(diff)
    editor.show(document)
    pane.layoutSubtreeIfNeeded()
    read(line: 30)
    let column = try XCTUnwrap(surface.rows.wrap(ofLine: 30)).starts[1]
    editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    waitRows(diff, "前提: diff へ戻る") { !$0.isEmpty }
    surface.flush()
    let segment = surface.rows.segment(containing: Int(column), line: 30)
    XCTAssertGreaterThan(segment, 0, "前提: 読んでいた字は、diff でも行の途中の段に在る")
    XCTAssertEqual(surface.viewport.top, RowPosition(line: 30, offset: segment), "diff へ戻る")
  }

  /// 変更ファイルの一覧で次のファイルへ移っても、見せなくなる文書の面の見え方は戻さず、見えない面の行を折り返し直さない
  /// （面は文書の並びへ返り、その並びはまだ大きさを持たないので、折り返しを外すだけになる）。その文書を Files で見せたときに、
  /// コードの見え方になる。
  ///
  /// 見え方の確かめは、外す側が見え方を載せ直すとこのテストが落ちることを確かめて入れた。依っている前提は、次の diff を見せる
  /// 呼び出しの中で面の取引が確定すること（直後に確かめる）。面の取引を確定する経路を変えたときは、確かめ直す。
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
    let look = surface.presentation
    XCTAssertNotNil(surface.rows.wrapping, "前提: 並びに載った面は折り返している")
    let second = try tab.group.editor.openDiff(id("b.txt", .workingTree))
    XCTAssertTrue(tab.group.view.editor.diff === second, "前提: 本体は次のファイルの diff")
    XCTAssertNil(first.presented)
    XCTAssertEqual(surface.presentation, look, "見せなくなった面の見え方を戻さない")
    XCTAssertNil(surface.rows.wrapping, "見えない面の行を折り返し直さない")
    XCTAssertEqual(document.hunkLimit, LineDiff.gutter, "行差分の上限はガターの上限に戻る")
    tab.group.editor.show(document)
    XCTAssertEqual(surface.presentation, tab.group.view.editor.documentLook.presentation)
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
