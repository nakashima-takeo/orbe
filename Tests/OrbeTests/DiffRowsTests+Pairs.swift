import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 対の行を 1 行にまとめるインラインの並びと、変わった字。壊れると、書き換えた行が 2 行に分かれたまま出る・旧番号がずれる・
/// 消えた字と増えた字が別の行の字になる・読んでいた位置が別の行へ跳ぶ。
extension DiffRowsTests {
  /// 古い側 1〜4 と新しい側 1〜5 の区間に、対が 3 組。
  private var sample: LineCorrespondence {
    LineCorrespondence(
      hunks: [LineHunk(old: 1..<5, new: 1..<6)],
      pairs: [LinePair(old: 2, new: 1), LinePair(old: 3, new: 2), LinePair(old: 4, new: 4)])
  }

  /// 対の行は新しい側の行 1 行で、旧番号を持つ。連続する対は 1 つの区間になり、余りの削除行は、余りの区間の新しい側の始まりの
  /// 境に置く。並列の並びは対に依らない。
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
    let old = DiffRows.Side(TextRope("0\n1\n2\n3\n4\n5"))
    let side = DiffRows.side(sample, old: old, new: new)
    let unpaired = DiffRows.side(sample.hunks, old: old, new: new)
    XCTAssertEqual(side.left.insertions, unpaired.left.insertions)
    XCTAssertEqual(side.left.spans, unpaired.left.spans)
    XCTAssertEqual(side.right.spans, unpaired.right.spans)
  }

  /// 古い側の対の行のスレッドは、まとまった行の下に出る。側をまたぐ範囲は、まとまった行を両側の行として覆い、並列でも同じ
  /// 行を覆う（付けるコメントの範囲が、窓の幅で変わらない）。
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

  /// 乱数の版で、並びの全部の行の位置が、古い側に付けた錨を経て元に戻る。まとまった行の錨は、対の古い側の行。変わった字は、
  /// 消えた字を除けば新しい行、増えた字を除けば古い行になる。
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

  /// 並びの行 `rows` の位置が、錨を経て元に戻り、錨が上から下へ増える。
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

/// 並びに置くだけの絵の差し込み（絵を描かない）。
@MainActor
private final class StubZone: SurfaceZone {
  func picture(width: CGFloat) -> ZonePicture { ZonePicture(height: 10) }
  func zone(_ event: ZoneEvent) {}
}
