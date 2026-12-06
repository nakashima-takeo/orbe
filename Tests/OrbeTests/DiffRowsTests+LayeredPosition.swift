import OrbeEditorCore
import XCTest

@testable import Orbe

/// 3 層差分の位置変換・可視行（`DiffRows+LayeredPosition`）のバグ疑い B1〜B3 再現テスト。
extension DiffRowsTests {
  /// 同一 `head.upperBound` を共有する連続セグメント（`AM` 分割・変更直後の純粋追加）で、
  /// 後続セグメントの行が `layeredAnchor` → `layeredLineRow` の往復で元の行へ戻る（B1 再現テスト）。
  func testLayeredAnchorRoundTripsAcrossSegmentsSharingHeadBoundary() {
    // AM: 新規 10 行ステージ、5 行目だけ再編集 → head 0..<0 を共有する 3 セグメントへ分割
    let index = (0..<10).map { "l\($0)" }.joined(separator: "\n") + "\n"
    var workLines = (0..<10).map { "l\($0)" }
    workLines[4] = "EDITED4"
    let work = workLines.joined(separator: "\n") + "\n"
    let amSegs = DiffLayers.merge(
      staged: DiffRows.hunks(old: nil, new: TextRope(index), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(
        old: TextRope(index), new: TextRope(work), limit: EditorDiff.hunkLimit))
    XCTAssertEqual(amSegs.count, 3, "前提: AM 分割で head 0..<0 を共有する 3 セグメント")

    let anchor8 = DiffRows.layeredAnchor(at: LineRow(line: 8), amSegs, side: false)
    let back8 = DiffRows.layeredLineRow(of: anchor8, amSegs, side: false)
    XCTExpectFailure("B1: layeredLineRow が head.upperBound 共有の先頭セグメントに命中して別行へ跳ぶ") {
      XCTAssertEqual(back8, LineRow(line: 8), "AM 分割の 3 番目セグメントの行 8 が往復で戻る")
    }

    // 既存ファイルで変更直後に純粋追加（head.upperBound == 4 を共有する 2 セグメント）
    let adjSegs = [
      DiffLayers.Segment(head: 2..<4, index: 2..<5, worktree: 2..<5, kind: .staged),
      DiffLayers.Segment(head: 4..<4, index: 5..<5, worktree: 5..<7, kind: .unstaged),
    ]
    let anchor6 = DiffRows.layeredAnchor(at: LineRow(line: 6), adjSegs, side: false)
    let back6 = DiffRows.layeredLineRow(of: anchor6, adjSegs, side: false)
    XCTExpectFailure("B1: 変更直後の純粋追加で先頭セグメントに命中し行 6 が行 4 へ跳ぶ") {
      XCTAssertEqual(back6, LineRow(line: 6), "隣接純粋追加の行 6 が往復で戻る")
    }
  }

  /// 重なり上段の `index` 行や `worktree` が空のブロック（`AD`・③足して消す）の下段差し込み行で、
  /// `layeredAnchor` → `layeredLineRow` がブロック外やファイル末尾へ飛ばない（B2 再現テスト）。
  func testLayeredAnchorForUpperIndexAndEmptyWorktreeInsertionsStaysInBlock() {
    // ① 再編集（境 1）の上段 index 追加行（offset -2: 上段 HEAD -3, 上段 index -2, 下段 index -1）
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
    XCTExpectFailure("B2: 上段 index 行が hunk.oldLines.upperBound + added 0 になりブロック下の文脈行へ跳ぶ") {
      XCTAssertLessThan(backUpper.offset, 0, "上段 index 行がブロック下の実在行 2 へ飛び出さない")
      XCTAssertEqual(backUpper.line, 1)
    }

    // AD: 新規 3 行ステージ後に手元削除（境 0 に上段 index 3 行＋下段 index 3 行 = 計 6 行）
    let adSegs = DiffLayers.merge(
      staged: DiffRows.hunks(old: nil, new: TextRope("a0\na1\na2\n"), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: TextRope("a0\na1\na2\n"), new: nil, limit: EditorDiff.hunkLimit)
    )
    let lowerDeleted = LineRow(line: 0, offset: -2)
    let backAD = DiffRows.layeredLineRow(
      of: DiffRows.layeredAnchor(at: lowerDeleted, adSegs, side: false), adSegs, side: false)
    XCTExpectFailure("B2: worktree 空の AD 下段差し込み行が added 0 になり末尾ダミー行（offset 0）へ跳ぶ") {
      XCTAssertLessThan(backAD.offset, 0, "AD の下段差し込み行が末尾ダミー行へ飛び出さない")
    }
  }

  /// 巨大重なり（1,000 行 `AD`）のスクロール途中で `runs.isEmpty && top.offset < 0` のとき、
  /// `layeredIndexLines` が見えている下段先頭の `index` 行範囲（0 付近）を返す（B3 再現テスト）。
  func testLayeredIndexLinesTracksVisibleSliceInLargeOverlap() {
    let lines = (0..<1_000).map { "line\($0)" }.joined(separator: "\n") + "\n"
    let adSegs = DiffLayers.merge(
      staged: DiffRows.hunks(old: nil, new: TextRope(lines), limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: TextRope(lines), new: nil, limit: EditorDiff.hunkLimit))
    // 境 0 の総差し込み行数は 2,002（上段 1,001＋下段 1,001）。下段先頭は offset = -1,001。
    let lowerStart = LineRow(line: 0, offset: -(adSegs[0].index.count))
    let visible = DiffRows.layeredIndexLines(
      from: lowerStart, runs: [], count: 40, adSegs, side: false)
    XCTExpectFailure("B3: layeredIndexLines が境全体の差し込み総数を index オフセットに誤算し末尾 1 行だけを返す") {
      XCTAssertEqual(visible.first?.lowerBound, 0, "下段先頭の index 行 0 付近が色付け優先範囲に入る")
      XCTAssertGreaterThanOrEqual(visible.first?.count ?? 0, 20, "1 画面分の行数が含まれる")
    }
  }
}
