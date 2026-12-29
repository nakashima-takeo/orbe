import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

extension DiffRowsTests {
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

private struct FoldedDiff {
  let hunks: [LineHunk]
  let old: DiffRows.Side
  let new: DiffRows.Side
  let notes: DiffRows.Notes
  let thread: FoldStubZone
  let folds: [DiffFolds.Fold]
}

@MainActor
private final class FoldStubZone: SurfaceZone {
  func picture(width: CGFloat) -> ZonePicture { ZonePicture(height: 10) }
  func zone(_ event: ZoneEvent) {}
}
