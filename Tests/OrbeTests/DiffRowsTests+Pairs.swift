import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension DiffRowsTests {
  private var sample: LineCorrespondence {
    LineCorrespondence(
      hunks: [LineHunk(old: 1..<5, new: 1..<6)],
      pairs: [LinePair(old: 2, new: 1), LinePair(old: 3, new: 2), LinePair(old: 4, new: 4)])
  }

  func testPairedLinesTakeOneRowBetweenTheRemainders() {
    let new = DiffRows.Side(TextRope("0\n1\n2\n3\n4\n5\n6"))
    let rows = DiffRows.inline(sample, new: new)
    XCTAssertEqual(
      rows.insertions,
      [RowInsertion(line: 1, content: .lines([InsertedLine(line: 1, style: DiffStyle.removed)]))])
    XCTAssertEqual(
      rows.spans,
      [
        LineSpan(line: 0, otherNumber: 1),
        LineSpan(line: 1, style: DiffStyle.modified, otherNumber: 3),
        LineSpan(line: 3, style: DiffStyle.added),
        LineSpan(line: 4, style: DiffStyle.modified, otherNumber: 5),
        LineSpan(line: 5, style: DiffStyle.added), LineSpan(line: 6, otherNumber: 6),
      ])
  }

  func testNotesTreatAPairedLineAsOneRow() {
    let zone = StubZone()
    let range = DiffLineRange(
      start: DiffLine(version: .old, line: 3), end: DiffLine(version: .new, line: 3))
    let notes = DiffRows.Notes(
      zones: [DiffRows.Zone(version: .old, line: 3, zone: zone)],
      overrides: [DiffRows.Override(range: range, kind: .thread)])
    let new = DiffRows.Side(TextRope("0\n1\n2\n3\n4\n5\n6"))
    let inline = DiffRows.inline(sample, new: new, notes: notes)
    XCTAssertEqual(
      inline.insertions.map(\.line), [1, 3], "余りの削除行と、まとまった行（新しい側 2）の後のスレッド")
    let covered = DiffRows.coveredLines(of: range, sample)
    XCTAssertEqual(covered.old, 3..<4)
    XCTAssertEqual(covered.new, 2..<4)
    let threaded = { (rows: SurfaceRows, lines: Int) in
      InlineRow.all(rows, lines: lines).filter { row in
        row.source == nil
          && rows.spans.last { $0.line <= row.line }?.override == DiffStyle.threadOverride
      }.map(\.line)
    }
    XCTAssertEqual(threaded(inline, 7), [2, 3])
    let side = DiffRows.side(
      sample, old: DiffRows.Side(TextRope("0\n1\n2\n3\n4\n5")), new: new, notes: notes)
    XCTAssertEqual(threaded(side.left, 6), [3])
    XCTAssertEqual(threaded(side.right, 7), [2, 3])
  }

  func testCommentRangesKeepTheOrderOfGitHub() throws {
    var reversed = 0
    for (old, new) in (0...3).flatMap({ old in (0...3).map { (old, $0) } }) where old + new > 0 {
      for pairs in pairings(old: 1..<(1 + old), new: 1..<(1 + new)) {
        let lines = LineCorrespondence(
          hunks: [
            LineHunk(old: 1..<(1 + old), new: 1..<(1 + new)),
            LineHunk(old: (2 + old)..<(3 + old), new: (2 + new)..<(3 + new)),
          ], pairs: pairs)
        reversed += try assertCommentRanges(lines, old: old + 4, new: new + 4)
      }
    }
    XCTAssertGreaterThan(reversed, 0, "前提: 並びの順と GitHub の順が違う範囲がある")
  }

  private func assertCommentRanges(_ lines: LineCorrespondence, old: Int, new: Int) throws -> Int {
    let side = DiffRows.Side(TextRope(Array(repeating: "x", count: new).joined(separator: "\n")))
    let rows = InlineRow.all(DiffRows.inline(lines, new: side), lines: new)
    let order = gitHubOrder(lines, old: old, new: new)
    let isOrdered = { (range: DiffLineRange) in
      try XCTUnwrap(order[range.first]) <= XCTUnwrap(order[range.end])
    }
    var reversed = 0
    let ends = rows.indices.flatMap { first in (first..<rows.count).map { (first, $0) } }
    for (first, last) in ends {
      let range = DiffLineRange(start: rows[first].diffLine, end: rows[last].diffLine)
      let made = DiffRows.commentRange(range, lines)
      XCTAssertTrue(try isOrdered(made), "\(lines) \(range) \(made)")
      guard try !isOrdered(range) else {
        XCTAssertEqual(made, range, "\(lines)")
        continue
      }
      reversed += 1
      let start = try XCTUnwrap(rows[first...last].firstIndex { $0.oldLine != nil })
      let line = DiffLine(version: .old, line: try XCTUnwrap(rows[start].oldLine))
      XCTAssertEqual(made, DiffLineRange(start: line, end: range.end), "\(lines)")
      let notes = DiffRows.Notes(overrides: [DiffRows.Override(range: made, kind: .draft)])
      let noted = InlineRow.all(DiffRows.inline(lines, new: side, notes: notes), lines: new)
      let grounded = noted.indices.filter { noted[$0].override == DiffStyle.draftOverride }
      XCTAssertEqual(grounded, Array(start...last), "\(lines) \(range)")
    }
    return reversed
  }

  private func pairings(old: Range<Int>, new: Range<Int>) -> [[LinePair]] {
    guard let first = old.first else { return [[]] }
    let rest = old.dropFirst()
    return pairings(old: rest, new: new)
      + new.flatMap { line in
        pairings(old: rest, new: (line + 1)..<new.upperBound).map {
          [LinePair(old: first, new: line)] + $0
        }
      }
  }

  private func gitHubOrder(_ lines: LineCorrespondence, old: Int, new: Int) -> [DiffLine: Int] {
    var order: [DiffLine: Int] = [:]
    var (oldNext, newNext) = (0, 0)
    for hunk in lines.hunks + [LineHunk(old: old..<old, new: new..<new)] {
      for (oldLine, newLine) in zip(
        oldNext..<hunk.oldLines.lowerBound, newNext..<hunk.newLines.lowerBound)
      {
        let rank = order.count
        order[DiffLine(version: .old, line: oldLine)] = rank
        order[DiffLine(version: .new, line: newLine)] = rank
      }
      for line in hunk.oldLines { order[DiffLine(version: .old, line: line)] = order.count }
      for line in hunk.newLines { order[DiffLine(version: .new, line: line)] = order.count }
      (oldNext, newNext) = (hunk.oldLines.upperBound, hunk.newLines.upperBound)
    }
    return order
  }

  func testRandomPairsKeepPositionsAndCharacters() {
    var versions = PairedVersions(seed: 0x41)
    var modifiedCount = 0
    for round in 0..<200 {
      let old = versions.lines(12)
      let new = versions.edited(old)
      let comparison = LineComparison(from: old, to: new)
      let lines = LineCorrespondence(comparison)
      let rows = DiffRows.inline(lines, new: DiffRows.Side(TextRope(new.joined(separator: "\n"))))
      let made = DiffRows.inlineCharacters(comparison.pairs)
      assertPositionsRoundTrip(
        InlineRow.all(rows, lines: new.count), "回 \(round)",
        anchor: { DiffRows.anchor(at: $0, lines, side: false) },
        lineRow: { DiffRows.lineRow(of: $0, lines, side: false) })
      for row in InlineRow.all(rows, lines: new.count) where row.style == DiffStyle.modified {
        guard let oldLine = row.otherLine else { return XCTFail("旧番号が無い") }
        modifiedCount += 1
        XCTAssertEqual(
          DiffRows.anchor(at: row.position, lines, side: false),
          DiffRows.Anchor(line: oldLine, added: 0), "回 \(round)")
        XCTAssertEqual(
          RewrittenLine(
            new[row.line], made.characters.spans(ofLine: row.line),
            made.inserted.inserted(into: row.line, of: nil), source: { old[$0.sourceLine] }),
          RewrittenLine(before: old[oldLine], after: new[row.line]), "回 \(round)")
      }
    }
    XCTAssertGreaterThan(modifiedCount, 200, "前提: まとまった行がある")
  }

  func testRandomPairsFaceEachOtherSideBySide() {
    var versions = PairedVersions(seed: 0x44)
    var pairsUnderPads = 0
    for round in 0..<200 {
      let old = versions.lines(12)
      let new = versions.edited(old)
      let lines = LineCorrespondence(from: old, to: new)
      let side = DiffRows.side(lines, old: DiffRows.Side(old), new: DiffRows.Side(new))
      let left = SideItem.all(side.left, document: old)
      let right = SideItem.all(side.right, document: new)
      XCTAssertEqual(left.count, right.count, "回 \(round)")
      let rows = zip(left, right).map { [$0.text, $1.text] }
      let pairs: [[String?]] = lines.pairs.map { [old[$0.old], new[$0.new]] }
      let unchanged: [[String?]] = old.filter(new.contains).map { [$0, $0] }
      for facing in pairs + unchanged {
        XCTAssertTrue(rows.contains(facing), "回 \(round) \(facing)")
      }
      XCTAssertFalse(rows.contains([nil, nil]), "回 \(round)")
      for (above, row) in zip(rows, rows.dropFirst()) where above.contains(nil) {
        if pairs.contains(row) { pairsUnderPads += 1 }
        guard !pairs.contains(row), !unchanged.contains(row) else { continue }
        XCTAssertTrue(
          zip(above, row).allSatisfy { $0 != nil || $1 == nil },
          "余りの行は、詰め物より上に並ぶ: 回 \(round) \(row)")
      }
      let styles = { (items: [SideItem], changed: Int) in
        zip(rows, items).allSatisfy { row, item in
          let style = item.isPad ? DiffStyle.pad : row[0] == row[1] ? nil : changed
          return item.row?.style == style
        }
      }
      XCTAssertTrue(styles(left, DiffStyle.removed), "回 \(round)")
      XCTAssertTrue(styles(right, DiffStyle.added), "回 \(round)")
    }
    XCTAssertGreaterThan(pairsUnderPads, 100, "前提: 詰め物のすぐ下に対の行が来る")
  }

  func testRandomPairsKeepPositionsSideBySide() {
    var versions = PairedVersions(seed: 0x45)
    for round in 0..<200 {
      let old = versions.lines(12)
      let new = versions.edited(old)
      let lines = LineCorrespondence(from: old, to: new)
      let side = DiffRows.side(lines, old: DiffRows.Side(old), new: DiffRows.Side(new))
      assertPositionsFollowTheLeftLines(
        left: SideItem.all(side.left, document: old),
        right: SideItem.all(side.right, document: new), "回 \(round)",
        anchor: { DiffRows.anchor(at: $0, lines, side: true) },
        lineRow: { DiffRows.lineRow(of: $0, lines, side: true) })
    }
  }

  func assertPositionsFollowTheLeftLines(
    left: [SideItem], right: [SideItem], _ label: String, anchor: (LineRow) -> DiffRows.Anchor,
    lineRow: (DiffRows.Anchor) -> LineRow
  ) {
    assertPositionsRoundTrip(right.compactMap(\.row), label, anchor: anchor, lineRow: lineRow)
    for case (.row(let old, _), .row(let new, _)) in zip(left, right) where old.source == nil {
      XCTAssertEqual(
        anchor(new.position), DiffRows.Anchor(line: old.line, added: 0), "\(label) \(new)")
    }
  }

  func assertPositionsRoundTrip(
    _ rows: [InlineRow], _ label: String, anchor: (LineRow) -> DiffRows.Anchor,
    lineRow: (DiffRows.Anchor) -> LineRow
  ) {
    var previous: DiffRows.Anchor?
    for row in rows {
      let made = anchor(row.position)
      XCTAssertEqual(lineRow(made), row.position, "\(label) \(row) \(made)")
      if let previous {
        XCTAssertTrue(
          (previous.line, previous.added) < (made.line, made.added), "\(label) \(previous) \(made)")
      }
      previous = made
    }
  }
}

@MainActor
private final class StubZone: SurfaceZone {
  func picture(width: CGFloat) -> ZonePicture { ZonePicture(height: 10) }
  func zone(_ event: ZoneEvent) {}
}
