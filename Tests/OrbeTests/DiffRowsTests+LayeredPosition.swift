import OrbeEditorCore
import XCTest

@testable import Orbe

/// 3 層差分の位置変換・可視行（`DiffRows+LayeredPosition`）の検証。
extension DiffRowsTests {
  /// 同一 `head.upperBound` を共有する連続セグメント（`AM` 分割・変更直後の純粋追加）で、
  /// すべての行がインライン・並列とも `layeredAnchor` → `layeredLineRow` の往復で元の行へ戻る。
  func testLayeredAnchorRoundTripsAcrossSegmentsSharingHeadBoundary() {
    let index = (0..<10).map { "l\($0)" }.joined(separator: "\n") + "\n"
    var workLines = (0..<10).map { "l\($0)" }
    workLines[4] = "EDITED4"
    let work = workLines.joined(separator: "\n") + "\n"
    let amSegs = DiffLayers.merge(
      staged: DiffRows.hunks(old: nil, new: TextRope(index), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(
        old: TextRope(index), new: TextRope(work), limit: EditorDiff.hunkLimit))
    XCTAssertEqual(amSegs.count, 3, "前提: AM 分割で head 0..<0 を共有する 3 セグメント")

    for side in [false, true] {
      let rows =
        side
        ? DiffRows.layeredSide(
          amSegs, old: DiffRows.Side(nil), new: DiffRows.Side(TextRope(work))
        ).right
        : DiffRows.layeredInline(amSegs, new: DiffRows.Side(TextRope(work)))
      assertEveryRowRoundTrips(
        rows, lineCount: TextRope(work).lineCount, segments: amSegs, side: side)
    }

    // 既存ファイルで変更直後に純粋追加（head.upperBound == 4 を共有する 2 セグメント）
    let adjSegs = [
      DiffLayers.Segment(head: 2..<4, index: 2..<5, worktree: 2..<5, kind: .staged),
      DiffLayers.Segment(head: 4..<4, index: 5..<5, worktree: 5..<7, kind: .unstaged),
    ]
    for side in [false, true] {
      let anchor6 = DiffRows.layeredAnchor(at: LineRow(line: 6, segment: 1), adjSegs, side: side)
      let back6 = DiffRows.layeredLineRow(of: anchor6, adjSegs, side: side)
      XCTAssertEqual(back6, LineRow(line: 6, segment: 1), "隣接純粋追加の行 6 が往復で戻る (side=\(side))")
    }
  }

  /// 重なり上段の `index` 行や `worktree` が空のブロック（`AD`・`MD`・③足して消す）の下段差し込み行、
  /// 複数行部分重なりを含む全パターンで、全行がブロック内外へ飛ばず厳密に往復一致する。
  func testLayeredAnchorForUpperIndexAndEmptyWorktreeInsertionsStaysInBlock() {
    let head = "k0\na=1\nk2\nk3\n"
    let index = "k0\na=2\nk2\nk3\n"
    let work = "k0\na=3\nk2\nk3\n"
    let segs = DiffLayers.merge(
      staged: DiffRows.hunks(
        old: TextRope(head), new: TextRope(index), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(
        old: TextRope(index), new: TextRope(work), limit: EditorDiff.hunkLimit))
    let upperIndex = LineRow(line: 1, offset: -2)
    let backUpper = DiffRows.layeredLineRow(
      of: DiffRows.layeredAnchor(at: upperIndex, segs, side: false), segs, side: false)
    XCTAssertEqual(backUpper, upperIndex, "上段 index 行がブロック下の文脈行へ飛び出さず元の行へ戻る")

    struct Sample {
      let name: String
      let head: String?
      let index: String?
      let work: String?
    }
    let samples = [
      Sample(name: "①再編集", head: head, index: index, work: work),
      Sample(name: "③足して消す", head: "k0\nk1\n", index: "k0\ntemp\nk1\n", work: "k0\nk1\n"),
      Sample(name: "④消して戻す", head: "k0\ndel\nk2\n", index: "k0\nk2\n", work: "k0\ndel\nk2\n"),
      Sample(name: "AD", head: nil, index: "a0\na1\na2\n", work: nil),
      Sample(name: "MD", head: "m0\nm1\nm2\nm3\n", index: "m0\nM1\nm2\nm3\n", work: nil),
      Sample(name: "DU", head: "d0\nd1\n", index: nil, work: "w0\nw1\nw2\n"),
      Sample(
        name: "複数行部分重なり",
        head: "h0\ns1\ns2\ns3\ns4\nh5\n",
        index: "h0\nS1a\nS1b\ns2\ns3\nS4\nh5\n",
        work: "h0\nW1\nS1b\ns2\ns3\nW4a\nW4b\nh5\n"
      ),
    ]
    for sample in samples {
      let sHunks = DiffRows.hunks(
        old: sample.head.map(TextRope.init), new: sample.index.map(TextRope.init),
        limit: EditorDiff.hunkLimit)
      let uHunks = DiffRows.hunks(
        old: sample.index.map(TextRope.init), new: sample.work.map(TextRope.init),
        limit: EditorDiff.hunkLimit)
      let segments = DiffLayers.merge(staged: sHunks, unstaged: uHunks)
      let oldSide = DiffRows.Side(sample.head.map(TextRope.init))
      let newSide = DiffRows.Side(sample.work.map(TextRope.init))
      for side in [false, true] {
        let rows =
          side
          ? DiffRows.layeredSide(segments, old: oldSide, new: newSide).right
          : DiffRows.layeredInline(segments, new: newSide)
        assertEveryRowRoundTrips(
          rows, lineCount: newSide.lines, segments: segments, side: side, label: sample.name)
      }
    }
  }

  /// 巨大重なり（1,000 行 `AD`・`MD`）のスクロール途中で `runs.isEmpty && top.offset < 0` のとき、
  /// `layeredIndexLines` がインライン・並列とも見えている上段・下段の `index` 行範囲を正確に返す。
  func testLayeredIndexLinesTracksVisibleSliceInLargeOverlap() {
    let lines = (0..<1_000).map { "line\($0)" }.joined(separator: "\n") + "\n"
    let adSegs = DiffLayers.merge(
      staged: DiffRows.hunks(old: nil, new: TextRope(lines), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: TextRope(lines), new: nil, limit: EditorDiff.hunkLimit))
    let count = adSegs[0].index.count
    for side in [false, true] {
      // 下段先頭は offset = -count（index 行 0 付近）
      let lowerStart = LineRow(line: 0, offset: -count)
      let visible = DiffRows.layeredIndexLines(
        from: lowerStart, runs: [], count: 40, adSegs, side: side)
      XCTAssertEqual(visible, [0...40], "下段先頭の index 行 0...40 が返る (side=\(side))")

      // 上段末尾と下段先頭を跨ぐ位置では両方の可視区間を返す
      let straddle = LineRow(line: 0, offset: -(count + 10))
      let both = DiffRows.layeredIndexLines(
        from: straddle, runs: [], count: 30, adSegs, side: side)
      XCTAssertEqual(
        both, [(count - 10)...(count - 1), 0...20], "上段末尾と下段先頭の 2 区間を返す (side=\(side))")
    }

    // 巨大 MD（インライン: HEAD 削除 + index 追加 + index 削除）で上段 index 先頭・下段 index 先頭を追う
    let headLines = (0..<1_000).map { "head\($0)" }.joined(separator: "\n") + "\n"
    let mdSegs = DiffLayers.merge(
      staged: DiffRows.hunks(
        old: TextRope(headLines), new: TextRope(lines), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: TextRope(lines), new: nil, limit: EditorDiff.hunkLimit))
    let mdCount = mdSegs[0].index.count
    XCTAssertEqual(
      DiffRows.layeredIndexLines(
        from: LineRow(line: 0, offset: -(mdCount * 2)), runs: [], count: 40, mdSegs, side: false),
      [0...40], "MD 上段 index 先頭")
    XCTAssertEqual(
      DiffRows.layeredIndexLines(
        from: LineRow(line: 0, offset: -mdCount), runs: [], count: 40, mdSegs, side: false),
      [0...40], "MD 下段 index 先頭")
  }

  /// 同一 `worktree` 境に複数セグメント（先行削除＋後続 `.overlap`、先行 `.overlap`＋後続削除）が並ぶとき、
  /// 表示窓が `.overlap` と交差しない前後両方向のスクロールでも `layeredIndexLines` がクラッシュせず空を返す。
  func testLayeredIndexLinesAtMultiSegmentBoundaryDoesNotCrashWhenOutsideOverlap() {
    // 先行 .unstaged 削除 50 行 + 後続 .overlap（同一 worktree 境 0 に並ぶ）
    let beforeOverlap = [
      DiffLayers.Segment(head: 0..<50, index: 0..<50, worktree: 0..<0, kind: .unstaged),
      DiffLayers.Segment(
        head: 50..<52, index: 50..<52, worktree: 0..<0,
        kind: .overlap(
          staged: [LineHunk(old: 50..<52, new: 50..<52)],
          unstaged: [LineHunk(old: 50..<52, new: 0..<0)])),
    ]
    // 先行 .overlap + 後続 .staged 削除 50 行（同一 worktree 境 0 に並ぶ）
    let afterOverlap = [
      DiffLayers.Segment(
        head: 0..<2, index: 0..<2, worktree: 0..<0,
        kind: .overlap(
          staged: [LineHunk(old: 0..<2, new: 0..<2)],
          unstaged: [LineHunk(old: 0..<2, new: 0..<0)])),
      DiffLayers.Segment(head: 2..<52, index: 2..<2, worktree: 0..<0, kind: .staged),
    ]
    for side in [false, true] {
      let totalBefore = DiffRows.LayeredMap(segments: beforeOverlap, side: side)
        .boundaryInsertedTotal(at: 0)
      XCTAssertEqual(
        DiffRows.layeredIndexLines(
          from: LineRow(line: 0, offset: -totalBefore), runs: [], count: 10, beforeOverlap,
          side: side),
        [], "先行削除のみを見ている窓では .overlap と交差せず空 (side=\(side))")
      XCTAssertEqual(
        DiffRows.layeredIndexLines(
          from: LineRow(line: 0, offset: -10), runs: [], count: 10, afterOverlap, side: side),
        [], "後続削除のみを見ている窓では .overlap と交差せず空 (side=\(side))")
    }
  }

  /// `SurfaceRows` に並ぶ全行（差し込み行＋文書行）が `layeredAnchor` ↔ `layeredLineRow` で厳密に往復一致し、
  /// 錨の `(line, added)` が上から下へ狭義単調増加することを検証する。
  private func assertEveryRowRoundTrips(
    _ rows: SurfaceRows, lineCount: Int, segments: [DiffLayers.Segment], side: Bool,
    label: String = ""
  ) {
    var insertedAtBoundary: [Int: Int] = [:]
    for insertion in rows.insertions {
      if case .lines(let lines) = insertion.content {
        insertedAtBoundary[insertion.line, default: 0] += lines.count
      }
    }
    var previous: DiffRows.Anchor?
    for line in 0...lineCount {
      let inserted = insertedAtBoundary[line] ?? 0
      for offset in (-inserted)..<0 {
        let row = LineRow(line: line, offset: offset, segment: 2)
        let anchor = DiffRows.layeredAnchor(at: row, segments, side: side)
        let back = DiffRows.layeredLineRow(of: anchor, segments, side: side)
        XCTAssertEqual(back, row, "\(label) side=\(side) row=\(row) anchor=\(anchor)")
        if let previous {
          XCTAssertTrue(
            (previous.line, previous.added) < (anchor.line, anchor.added),
            "\(label) side=\(side) 単調増加: \(previous) < \(anchor)")
        }
        previous = anchor
      }
      if line < lineCount {
        let row = LineRow(line: line, segment: 1)
        let anchor = DiffRows.layeredAnchor(at: row, segments, side: side)
        let back = DiffRows.layeredLineRow(of: anchor, segments, side: side)
        XCTAssertEqual(back, row, "\(label) side=\(side) row=\(row) anchor=\(anchor)")
        if let previous {
          XCTAssertTrue(
            (previous.line, previous.added) < (anchor.line, anchor.added),
            "\(label) side=\(side) 単調増加: \(previous) < \(anchor)")
        }
        previous = anchor
      }
    }
  }
}
