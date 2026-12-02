import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

/// 畳みを載せた並び——面の畳みの配列と、畳みの始まりの境の帯。壊れると、帯が畳んだ行と別の所に出る・PR のスレッドが帯の
/// 下に回る・並列の左右で畳む行がずれて行が揃わない。
extension DiffRowsTests {
  /// 古い側 30 行・新しい側 32 行で、古い側 10 行目から削除 2 行と追加 4 行の区間。畳みは先頭（古い側 0..<7）と末尾（古い
  /// 側 15..<30・新しい側 17..<32）。新しい側の行 16（末尾の畳みの直前の文脈）にスレッド。
  private func folded() -> FoldedDiff {
    let old = DiffRows.Side(TextRope(String(repeating: "o\n", count: 29)))
    let new = DiffRows.Side(TextRope(String(repeating: "n\n", count: 31)))
    let hunks = [LineHunk(old: 10..<12, new: 10..<14)]
    let thread = FoldStubZone()
    var notes = DiffRows.Notes()
    notes.zones = [DiffRows.Zone(version: .new, line: 16, zone: thread)]
    let folds = DiffFolds.folds(hunks, old: old, new: new, opened: IndexSet()).map {
      DiffRows.Fold(lines: $0, labeled: FoldStubZone(), plain: FoldStubZone())
    }
    return FoldedDiff(
      hunks: hunks, old: old, new: new, notes: notes, thread: thread, folds: folds)
  }

  func testInlineFoldsTheNewSideAndPutsTheLabeledBandAtEachFoldStart() {
    let folded = folded()
    let (hunks, new, notes, thread, folds) = (
      folded.hunks, folded.new, folded.notes, folded.thread, folded.folds
    )
    XCTAssertEqual(folds.map(\.lines.new), [0..<7, 17..<32], "前提")
    let rows = DiffRows.inline(hunks, new: new, notes: notes, folds: folds)
    XCTAssertEqual(rows.folds, [0..<7, 17..<32])
    XCTAssertEqual(
      rows.insertions.filter { if case .zone = $0.content { true } else { false } },
      [
        RowInsertion(line: 0, content: .zone(folds[0].labeled)),
        RowInsertion(line: 17, content: .zone(thread)),
        RowInsertion(line: 17, content: .zone(folds[1].labeled)),
      ], "同じ境のスレッドの後")
  }

  func testSideFoldsTheSameRowsOnBothSidesWithTheLabelOnTheLeft() {
    let folded = folded()
    let (thread, folds) = (folded.thread, folded.folds)
    let rows = DiffRows.side(
      folded.hunks, old: folded.old, new: folded.new, notes: folded.notes, folds: folds)
    XCTAssertEqual(rows.left.folds, [0..<7, 15..<30])
    XCTAssertEqual(rows.right.folds, [0..<7, 17..<32])
    let zones = { (rows: SurfaceRows) in
      rows.insertions.filter { if case .lines = $0.content { false } else { true } }
    }
    XCTAssertEqual(
      zones(rows.left),
      [
        RowInsertion(line: 0, content: .zone(folds[0].labeled)),
        RowInsertion(line: 15, content: .gap(thread)),
        RowInsertion(line: 15, content: .zone(folds[1].labeled)),
      ])
    XCTAssertEqual(
      zones(rows.right),
      [
        RowInsertion(line: 0, content: .zone(folds[0].plain)),
        RowInsertion(line: 17, content: .zone(thread)),
        RowInsertion(line: 17, content: .zone(folds[1].plain)),
      ], "左右で同じ順番の項目")
  }
}

/// 畳みの場の行差分・両側の大きさ・注記・スレッドの絵・畳み。
private struct FoldedDiff {
  let hunks: [LineHunk]
  let old: DiffRows.Side
  let new: DiffRows.Side
  let notes: DiffRows.Notes
  let thread: FoldStubZone
  let folds: [DiffRows.Fold]
}

/// 並びに置くだけの絵の差し込み（絵を描かない）。
@MainActor
private final class FoldStubZone: SurfaceZone {
  func picture(width: CGFloat) -> ZonePicture { ZonePicture(height: 10) }
  func zone(_ event: ZoneEvent) {}
}
