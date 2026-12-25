import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DiffRowsTests {
  private var noted: Noted {
    let old = ["a", "", "del 0", "del 1", "ctx", "end"].map { $0 + "\n" }.joined()
    let new = (["a", ""] + (0..<8).map { "add \($0)" } + ["ctx", "}", "end"])
      .map { $0 + "\n" }.joined()
    return Noted(
      hunks: LineDiff.hunks(base: old, current: TextRope(new)), new: DiffRows.Side(TextRope(new)))
  }

  func testInlineNotesPlaceZonesUnderTheirRowsAndSplitTheRemovedBlock() {
    let (hunks, new) = (noted.hunks, noted.new)
    let (above, removed, context) = (StubZone(), StubZone(), StubZone())
    var notes = DiffRows.Notes()
    notes.zones = [
      DiffRows.Zone(version: .new, line: 1, zone: above),
      DiffRows.Zone(version: .old, line: 2, zone: removed),
      DiffRows.Zone(version: .old, line: 4, zone: context),
    ]
    notes.overrides = [
      .init(range: .at(.old, 2), kind: .thread), .init(range: .at(.old, 4), kind: .thread),
      .init(range: .at(.new, 1), kind: .thread),
    ]
    let rows = DiffRows.inline(hunks, new: new, notes: notes)
    XCTAssertEqual(
      rows.insertions,
      [
        RowInsertion(line: 2, content: .zone(above)),
        RowInsertion(
          line: 2,
          content: .lines([
            InsertedLine(line: 2, style: DiffStyle.removed, override: DiffStyle.threadOverride)
          ])),
        RowInsertion(line: 2, content: .zone(removed)),
        RowInsertion(line: 2, content: .lines([InsertedLine(line: 3, style: DiffStyle.removed)])),
        RowInsertion(line: 11, content: .zone(context)),
      ])
    XCTAssertEqual(rows.spans.first { $0.line == 1 }?.override, DiffStyle.threadOverride)
    XCTAssertEqual(
      rows.spans.first { $0.line == 10 }?.override, DiffStyle.threadOverride,
      "古い側の文脈の行 4 は新しい側の行 10")
    XCTAssertEqual(rows.spans.first { $0.line == 10 }?.otherNumber, 5, "割っても旧番号は続く")
  }

  func testSideNotesSitUnderTheirRowsWithGapsOnTheOtherSide() {
    var versions = PairedVersions(seed: 0x46)
    var gapsInsidePads = 0
    for round in 0..<150 {
      let old = versions.lines(12)
      let new = versions.edited(versions.edited(old))
      let lines = LineCorrespondence(from: old, to: new)
      let zones = [(DiffRows.Version.old, old), (.new, new)].flatMap { version, texts in
        texts.indices.filter { ($0 + round) % 2 == 0 }.map {
          DiffRows.Zone(version: version, line: $0, zone: StubZone())
        }
      }
      let items = { (notes: DiffRows.Notes) in
        let side = DiffRows.side(
          lines, old: DiffRows.Side(old), new: DiffRows.Side(new), notes: notes)
        return (
          left: SideItem.all(side.left, document: old),
          right: SideItem.all(side.right, document: new)
        )
      }
      let plain = items(DiffRows.Notes())
      let rows = Array(zip(plain.left, plain.right))
      var expected = (left: [SideItem](), right: [SideItem]())
      for (index, row) in rows.enumerated() {
        expected.left.append(row.0)
        expected.right.append(row.1)
        for zone in zones {
          let own = zone.version == .old ? row.0 : row.1
          guard !own.isPad, own.row?.line == zone.line else { continue }
          let id = ObjectIdentifier(zone.zone)
          expected.left.append(zone.version == .old ? .zone(id) : .gap(id))
          expected.right.append(zone.version == .old ? .gap(id) : .zone(id))
          let below = index + 1 < rows.count ? rows[index + 1] : row
          if row.0.isPad && below.0.isPad || row.1.isPad && below.1.isPad { gapsInsidePads += 1 }
        }
      }
      let noted = items(DiffRows.Notes(zones: zones))
      XCTAssertEqual(noted.left, expected.left, "回 \(round)")
      XCTAssertEqual(noted.right, expected.right, "回 \(round)")
    }
    XCTAssertGreaterThan(gapsInsidePads, 20, "前提: 詰め物の塊の途中に空きを置く")
  }

  func testCommentableRangesSplitSpansAndMarkRemovedLines() {
    let (hunks, new) = (noted.hunks, noted.new)
    let plain = DiffRows.inline(hunks, new: new)
    let empty = DiffRows.inline(hunks, new: new, notes: DiffRows.Notes())
    XCTAssertEqual(empty.insertions, plain.insertions)
    XCTAssertEqual(empty.spans, plain.spans)
    var notes = DiffRows.Notes()
    notes.commentable = DiffRows.CommentHunks(items: [.init(old: 3..<5, new: 0..<4)])
    let rows = DiffRows.inline(hunks, new: new, notes: notes)
    XCTAssertEqual(
      rows.spans,
      [
        LineSpan(line: 0, otherNumber: 1, markGroup: 0),
        LineSpan(line: 2, style: DiffStyle.added, markGroup: 0),
        LineSpan(line: 4, style: DiffStyle.added), LineSpan(line: 10, otherNumber: 5),
        LineSpan(line: 11, style: DiffStyle.added), LineSpan(line: 12, otherNumber: 6),
      ])
    XCTAssertEqual(
      rows.insertions,
      [
        RowInsertion(
          line: 2,
          content: .lines([
            InsertedLine(line: 2, style: DiffStyle.removed),
            InsertedLine(line: 3, style: DiffStyle.removed, markGroup: 0),
          ]))
      ])
  }

  func testRangesCoverTheRowsBetweenTheirEnds() {
    let hunks = noted.hunks
    let across = DiffLineRange(
      start: DiffLine(version: .old, line: 3), end: DiffLine(version: .new, line: 4))
    XCTAssertTrue(DiffRows.coveredLines(of: across, hunks) == (3..<4, 2..<5))
    let backward = DiffLineRange(
      start: DiffLine(version: .new, line: 1), end: DiffLine(version: .old, line: 3))
    XCTAssertTrue(
      DiffRows.coveredLines(of: backward, hunks) == (1..<4, 1..<2),
      "文脈の行から後ろの削除行まで——文脈の行は古い側の番号も持つ")
    let same = DiffLineRange(
      start: DiffLine(version: .new, line: 1), end: DiffLine(version: .new, line: 10))
    XCTAssertTrue(DiffRows.coveredLines(of: same, hunks) == (0..<0, 1..<11))
    XCTAssertTrue(DiffRows.inlineLines(of: same, hunks) == (1..<5, 1..<11))
    var notes = DiffRows.Notes()
    notes.overrides = [.init(range: same, kind: .draft)]
    let rows = DiffRows.inline(hunks, new: noted.new, notes: notes)
    guard case .lines(let removed) = rows.insertions.first?.content else {
      return XCTFail("前提: 削除行の塊")
    }
    XCTAssertEqual(removed.map(\.override), [DiffStyle.draftOverride, DiffStyle.draftOverride])
    XCTAssertEqual(rows.spans.first { $0.line == 1 }?.override, DiffStyle.draftOverride)
    XCTAssertNil(rows.spans.first { $0.line == 11 }?.override)
  }
}

private struct Noted {
  let hunks: [LineHunk]
  let new: DiffRows.Side
}

@MainActor
private final class StubZone: SurfaceZone {
  func picture(width: CGFloat) -> ZonePicture { ZonePicture(height: 10) }
  func zone(_ event: ZoneEvent) {}
}
