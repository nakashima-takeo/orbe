import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 対の行を 1 行にまとめるインラインの並びと、変わった字と、対の行を真横に並べる並列。壊れると、書き換えた行が 2 行に分かれた
/// まま出る・旧番号がずれる・消えた字と増えた字が別の行の字になる・並列で見比べる相手の行が真横に来ない・読んでいた位置が別の
/// 行へ跳ぶ。
extension DiffRowsTests {
  /// 古い側 1〜4 と新しい側 1〜5 の区間に、対が 3 組。
  private var sample: LineCorrespondence {
    LineCorrespondence(
      hunks: [LineHunk(old: 1..<5, new: 1..<6)],
      pairs: [LinePair(old: 2, new: 1), LinePair(old: 3, new: 2), LinePair(old: 4, new: 4)])
  }

  /// 対の行は新しい側の行 1 行で、旧番号を持つ。連続する対は 1 つの型の区間になり、余りの削除行は、余りの区間の新しい側の始まりの
  /// 境に置く。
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

  /// 並びのどの 2 行の間に引いても、コメントの範囲の始まりは、GitHub の順で終わりより後ろにならない。並びの順のままでは後ろに
  /// なる範囲は、間の行のうち最初の古い側の行から始まり、地の替わる行もその行から終わりの行まで。ほかの範囲はそのまま。変更区間は、
  /// 両側 3 行までで、対の組は結べるものの全部を試す。
  func testCommentRangesKeepTheOrderOfGitHub() throws {
    var reversed = 0
    for (old, new) in (0...3).flatMap({ old in (0...3).map { (old, $0) } }) where old + new > 0 {
      for pairs in pairings(old: 1..<(1 + old), new: 1..<(1 + new)) {
        // 前後と間に区間の外の行を 1 行ずつ置き、対の無い区間を後ろに続ける。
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

  /// 行の対応 `lines`（両側の行の数は `old`・`new`）の並びの、2 行の組の全部で範囲を確かめ、並びの順のままでは GitHub の順と逆に
  /// なる範囲の数を返す。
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

  /// 変更区間の古い側の行 `old` と新しい側の行 `new` に結べる対の組の全部（どちらの側も昇順）。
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

  /// GitHub の diff での行の順——変更区間の外の行は両側で 1 行、変更区間の中は古い側の行が全部先。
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
