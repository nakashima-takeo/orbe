import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

/// 畳みを載せた並び——面ごとの畳みの行の範囲。壊れると、畳みが変更行に掛かる・畳みが PR のスレッドの絵を隠す・並列の
/// 左右で畳む行がずれて行が揃わない。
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
    let folds = DiffFolds.folds(hunks, old: old, new: new, opened: IndexSet())
    return FoldedDiff(
      hunks: hunks, old: old, new: new, notes: notes, thread: thread, folds: folds)
  }

  func testInlineFoldsTheNewSideRowsAndKeepsTheThreadAboveTheFold() {
    let folded = folded()
    let (hunks, new, notes, thread, folds) = (
      folded.hunks, folded.new, folded.notes, folded.thread, folded.folds
    )
    XCTAssertEqual(folds.map(\.new), [0..<7, 17..<32], "前提")
    let rows = DiffRows.inline(hunks, new: new, notes: notes, folds: folds)
    XCTAssertEqual(rows.folds, [0..<7, 17..<32])
    XCTAssertEqual(
      rows.insertions.filter { if case .zone = $0.content { true } else { false } },
      [RowInsertion(line: 17, content: .zone(thread))], "畳みは差し込みを足さない")
  }

  func testSideFoldsTheSameNumberOfRowsOnBothSidesInTheSameOrder() {
    let folded = folded()
    let rows = DiffRows.side(
      folded.hunks, old: folded.old, new: folded.new, notes: folded.notes, folds: folded.folds)
    XCTAssertEqual(rows.left.folds, [0..<7, 15..<30])
    XCTAssertEqual(rows.right.folds, [0..<7, 17..<32])
    let zones = { (rows: SurfaceRows) in
      rows.insertions.filter { if case .lines = $0.content { false } else { true } }
    }
    XCTAssertEqual(zones(rows.left), [RowInsertion(line: 15, content: .gap(folded.thread))])
    XCTAssertEqual(zones(rows.right), [RowInsertion(line: 17, content: .zone(folded.thread))])
  }
}

/// 畳みの場の行差分・両側の大きさ・注記・スレッドの絵・畳み。
private struct FoldedDiff {
  let hunks: [LineHunk]
  let old: DiffRows.Side
  let new: DiffRows.Side
  let notes: DiffRows.Notes
  let thread: FoldStubZone
  let folds: [DiffFolds.Fold]
}

/// 並びに置くだけの絵の差し込み（絵を描かない）。
@MainActor
private final class FoldStubZone: SurfaceZone {
  func picture(width: CGFloat) -> ZonePicture { ZonePicture(height: 10) }
  func zone(_ event: ZoneEvent) {}
}
