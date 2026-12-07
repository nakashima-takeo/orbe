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
        head: "h0\na1\na2\na3\na4\na5\na6\nh7\n",
        index: "h0\nS1\nS2\nS3\nS4\nS5\nS6\nS7\nh7\n",
        work: "h0\nW1a\nW1b\nS2\nW3\nS5\nS6\nW7\nh7\n"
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
      if sample.name == "複数行部分重なり" {
        XCTAssertEqual(segments.count, 1, "前提: 単一の .overlap セグメント")
        if case .overlap(_, let unstaged)? = segments.first?.kind {
          XCTAssertGreaterThanOrEqual(unstaged.count, 3, "前提: 複数の未ステージハンクを含む")
        } else {
          XCTFail("前提: .overlap")
        }
      }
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

  /// 古い側（`HEAD`）が同じで新しい側が変わる作り直しで、異なる `segments` 間に見えている位置（折り返し段を含む）を
  /// インライン・並列とも引き継ぐ。
  func testLayeredAnchorCarriesPositionAcrossDifferentSegments() {
    let head = "k0\na=1\nk2\nb=10\nk4\n"
    let index = "k0\na=2\nk2\nb=20\nk4\n"
    let workBefore = "k0\na=3\nk2\nb=10\nk4\n"
    let before = mergeLayers(head, index, workBefore)
    let after = mergeLayers(head, index, "x0\nx1\nx2\n" + workBefore)

    let inline: [LineRow: LineRow] = [
      LineRow(line: 0, segment: 1): LineRow(line: 3, segment: 1),
      LineRow(line: 1, offset: -3, segment: 2): LineRow(line: 4, offset: -3, segment: 2),
      LineRow(line: 1, offset: -2, segment: 2): LineRow(line: 4, offset: -2, segment: 2),
      LineRow(line: 1, offset: -1, segment: 2): LineRow(line: 4, offset: -1, segment: 2),
      LineRow(line: 1, segment: 2): LineRow(line: 4, segment: 2),
      LineRow(line: 2, segment: 1): LineRow(line: 5, segment: 1),
    ]
    for (top, moved) in inline {
      XCTAssertEqual(
        carryLayered(top, from: before, to: after, side: false), moved,
        "インライン異 segments 引き継ぎ: \(top)")
    }
    let side: [LineRow: LineRow] = [
      LineRow(line: 0, segment: 1): LineRow(line: 3, segment: 1),
      LineRow(line: 1, offset: -1, segment: 2): LineRow(line: 4, offset: -1, segment: 2),
      LineRow(line: 1, segment: 2): LineRow(line: 4, segment: 2),
      LineRow(line: 2, segment: 1): LineRow(line: 5, segment: 1),
    ]
    for (top, moved) in side {
      XCTAssertEqual(
        carryLayered(top, from: before, to: after, side: true), moved,
        "並列異 segments 引き継ぎ: \(top)")
    }
  }

  /// 余剰行の縮小・消滅や `Int.min` 境界では先頭へクランプして折り返し段を 0 に戻す。
  func testLayeredAnchorClampsWhenExtraRunsShrinkOrVanish() {
    let head = "k0\na=1\nk2\n"
    let index = "k0\na=2\nk2\n"
    let longSegs = mergeLayers(head, index, "k0\nw1\nw2\nw3\nw4\nk2\n")
    let shortSegs = mergeLayers(head, index, "k0\nw1\nk2\n")

    XCTAssertEqual(
      carryLayered(LineRow(line: 1, offset: -2, segment: 3), from: longSegs, to: shortSegs),
      LineRow(line: 1, offset: -2, segment: 0),
      "余剰行縮小で超過した anchor.added は先頭余剰行へクランプし段 0 へ戻す")
    XCTAssertEqual(
      carryLayered(LineRow(line: 1, segment: 2), from: longSegs, to: shortSegs),
      LineRow(line: 1, offset: -2, segment: 0),
      "余剰行縮小で収まらない文書行も先頭余剰行の段 0 へクランプ")
    XCTAssertEqual(
      carryLayered(LineRow(line: 1, offset: -2, segment: 3), from: longSegs, to: []),
      LineRow(line: 2, segment: 0),
      "余剰行が消滅（total == 0）したら対応する HEAD 行の段 0 へ落ちる")
    XCTAssertEqual(
      DiffRows.layeredAnchor(
        at: LineRow(line: 1, offset: .min, segment: 3), longSegs, side: false),
      DiffRows.Anchor(line: 1, added: 0, segment: 0),
      "top.offset == .min でもオーバーフローせず先頭差し込み行・段 0 へクランプ")
    XCTAssertEqual(
      DiffRows.layeredLineRow(
        of: DiffRows.Anchor(line: 2, added: .min, segment: 3), shortSegs, side: false),
      LineRow(line: 1, offset: -2, segment: 0),
      "anchor.added == .min でもオーバーフローせず先頭余剰行・段 0 へクランプ")
  }

  private func mergeLayers(_ head: String?, _ index: String?, _ work: String?)
    -> [DiffLayers.Segment]
  {
    DiffLayers.merge(
      staged: DiffRows.hunks(
        old: head.map(TextRope.init), new: index.map(TextRope.init), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(
        old: index.map(TextRope.init), new: work.map(TextRope.init), limit: EditorDiff.hunkLimit))
  }

  private func carryLayered(
    _ top: LineRow, from: [DiffLayers.Segment], to: [DiffLayers.Segment], side: Bool = false
  ) -> LineRow {
    DiffRows.layeredLineRow(of: DiffRows.layeredAnchor(at: top, from, side: side), to, side: side)
  }

  /// 3 層インラインの `layeredOldLines` が、差し込み先頭（`top.offset < 0`）・複数 `runs`（畳み分断）・
  /// 最初の `run` より上の帯先頭・`runs: []`（全削除 `MD` の途中と `offset: .min`）を正しく `HEAD` 行へ写す。
  func testLayeredOldLinesHandlesEmptyRunsMultipleRunsAndNegativeOffset() {
    let head = "c0\na=1\nc1\nb=10\nc2\n"
    let index = "c0\na=2\nc1\nb=20\nc2\n"
    let work = "c0\na=3\nc1\nb=10\nc2\n"
    let segments = DiffLayers.merge(
      staged: DiffRows.hunks(
        old: TextRope(head), new: TextRope(index), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(
        old: TextRope(index), new: TextRope(work), limit: EditorDiff.hunkLimit))

    XCTAssertEqual(
      DiffRows.layeredOldLines(
        from: LineRow(line: 1, offset: -3), runs: [1...4], count: 3, segments),
      [1...4], "上段 HEAD 削除行（offset -3）から始まる")
    XCTAssertEqual(
      DiffRows.layeredOldLines(
        from: LineRow(line: 1, offset: -2), runs: [1...4], count: 3, segments),
      [2...5], "上段 index 追加行（offset -2）は次の HEAD 行から始まる")
    XCTAssertEqual(
      DiffRows.layeredOldLines(
        from: LineRow(line: 1, offset: -9), runs: [1...4], count: 3, segments),
      [1...4], "差し込み上端を超えた負の offset は先頭 HEAD 行で止まる")
    XCTAssertEqual(
      DiffRows.layeredOldLines(
        from: LineRow(line: 0), runs: [0...0, 3...4], count: 3, segments),
      [0...2, 4...5], "畳みで分断された複数 runs は区間ごとの下の削除行を含めて HEAD 行へ写す")
    XCTAssertEqual(
      DiffRows.layeredOldLines(
        from: LineRow(line: 0), runs: [2...4], count: 3, segments),
      [2...5], "先頭が最初の run より上なら最初の run の先頭から写す")

    // 全行削除 MD（runs: []）: 末尾の空行が HEAD/index で共通のため、
    // 上段（HEAD 200 + index 200 + 共通空行 1）+ 下段（index 201）= 602 差し込み行。
    let mdHead = (0..<200).map { "h\($0)" }.joined(separator: "\n") + "\n"
    let mdIndex = (0..<200).map { "i\($0)" }.joined(separator: "\n") + "\n"
    let mdSegs = DiffLayers.merge(
      staged: DiffRows.hunks(
        old: TextRope(mdHead), new: TextRope(mdIndex), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: TextRope(mdIndex), new: nil, limit: EditorDiff.hunkLimit))
    XCTAssertEqual(
      DiffRows.layeredOldLines(
        from: LineRow(line: 0, offset: -502), runs: [], count: 40, mdSegs),
      [100...140], "runs: [] の途中（HEAD 100 付近）は見えている HEAD 削除行から返す")
    XCTAssertEqual(
      DiffRows.layeredOldLines(
        from: LineRow(line: 0, offset: .min), runs: [], count: 40, mdSegs),
      [0...40], "runs: [] の先頭（offset: .min）は HEAD 0 から返す")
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
