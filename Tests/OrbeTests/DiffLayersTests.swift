import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 3 層分解（`DiffLayers.merge`）——隣接分離・純粋追加ハンク分割・複数行部分重なり・①〜④・`AM`/`AD`/`DU`/`MD`。
final class DiffLayersTests: OrbeTestCase {
  private func hunk(_ old: Range<Int>, _ new: Range<Int>) -> LineHunk {
    LineHunk(old: old, new: new)
  }

  /// 離れた変更・片側のみ・空入力で累積ずれが正しく伝播する。
  func testDisjointAndSingleSidedChangesPreserveOffsets() {
    XCTAssertEqual(DiffLayers.merge(staged: [], unstaged: []), [])

    let staged = [hunk(1..<2, 1..<4)]
    let unstaged = [hunk(6..<7, 6..<6)]
    let segments = DiffLayers.merge(staged: staged, unstaged: unstaged)
    XCTAssertEqual(
      segments,
      [
        DiffLayers.Segment(head: 1..<2, index: 1..<4, worktree: 1..<4, kind: .staged),
        DiffLayers.Segment(head: 4..<5, index: 6..<7, worktree: 6..<6, kind: .unstaged),
      ])
  }

  /// 端が接するだけの隣接ハンクは重なり扱いにせず分離し、開始位置が同じなら空区間が先に来る。
  func testAdjacentHunksStaySeparateInBoundaryOrder() {
    // 10 行目ステージ変更・11 行目未ステージ変更
    let adjacentMods = DiffLayers.merge(
      staged: [hunk(9..<10, 9..<10)], unstaged: [hunk(10..<11, 10..<11)])
    XCTAssertEqual(
      adjacentMods,
      [
        DiffLayers.Segment(head: 9..<10, index: 9..<10, worktree: 9..<10, kind: .staged),
        DiffLayers.Segment(head: 10..<11, index: 10..<11, worktree: 10..<11, kind: .unstaged),
      ])

    // 10 行目ステージ削除（I[9..<9]）直後の I[9..<10] 未ステージ変更 → 空区間が先
    let delThenMod = DiffLayers.merge(
      staged: [hunk(9..<10, 9..<9)], unstaged: [hunk(9..<10, 9..<10)])
    XCTAssertEqual(
      delThenMod,
      [
        DiffLayers.Segment(head: 9..<10, index: 9..<9, worktree: 9..<9, kind: .staged),
        DiffLayers.Segment(head: 10..<11, index: 9..<10, worktree: 9..<10, kind: .unstaged),
      ])

    // 10 行目ステージ追加（I[9..<10]）の直前（I[9..<9]）と直後（I[10..<10]）に未ステージ追加
    let addBefore = DiffLayers.merge(
      staged: [hunk(9..<9, 9..<10)], unstaged: [hunk(9..<9, 9..<11)])
    XCTAssertEqual(
      addBefore,
      [
        DiffLayers.Segment(head: 9..<9, index: 9..<9, worktree: 9..<11, kind: .unstaged),
        DiffLayers.Segment(head: 9..<9, index: 9..<10, worktree: 11..<12, kind: .staged),
      ])

    let addAfter = DiffLayers.merge(
      staged: [hunk(9..<9, 9..<10)], unstaged: [hunk(10..<10, 10..<12)])
    XCTAssertEqual(
      addAfter,
      [
        DiffLayers.Segment(head: 9..<9, index: 9..<10, worktree: 9..<10, kind: .staged),
        DiffLayers.Segment(head: 9..<9, index: 10..<10, worktree: 10..<12, kind: .unstaged),
      ])
  }

  /// 重なりの代表 4 パターン（① 再編集・② 元に戻す・③ 足して消す・④ 消して戻す）。
  func testFourCoreOverlapPatterns() {
    // ① 再編集 1→2→3 / ② 元に戻す 10→20→10
    let s1 = hunk(11..<12, 11..<12)
    let u1 = hunk(11..<12, 11..<12)
    XCTAssertEqual(
      DiffLayers.merge(staged: [s1], unstaged: [u1]),
      [
        DiffLayers.Segment(
          head: 11..<12, index: 11..<12, worktree: 11..<12,
          kind: .overlap(staged: [s1], unstaged: [u1]))
      ])

    // ③ 足して消す なし→print→なし
    let s3 = hunk(35..<35, 35..<36)
    let u3 = hunk(35..<36, 35..<35)
    XCTAssertEqual(
      DiffLayers.merge(staged: [s3], unstaged: [u3]),
      [
        DiffLayers.Segment(
          head: 35..<35, index: 35..<36, worktree: 35..<35,
          kind: .overlap(staged: [s3], unstaged: [u3]))
      ])

    // ④ 消して戻す a→なし→a
    let s4 = hunk(10..<11, 10..<10)
    let u4 = hunk(10..<10, 10..<11)
    XCTAssertEqual(
      DiffLayers.merge(staged: [s4], unstaged: [u4]),
      [
        DiffLayers.Segment(
          head: 10..<11, index: 10..<10, worktree: 10..<11,
          kind: .overlap(staged: [s4], unstaged: [u4]))
      ])
  }

  /// 純粋追加ハンク分割（`AM` で一部編集・途中に挿入・境界をまたぐ編集）。
  func testPureAdditionSplitting() {
    // AM: 10 行追加ステージ、5 行目だけ再編集
    let am = DiffLayers.merge(
      staged: [hunk(0..<0, 0..<10)], unstaged: [hunk(4..<5, 4..<5)])
    XCTAssertEqual(
      am,
      [
        DiffLayers.Segment(head: 0..<0, index: 0..<4, worktree: 0..<4, kind: .staged),
        DiffLayers.Segment(
          head: 0..<0, index: 4..<5, worktree: 4..<5,
          kind: .overlap(staged: [hunk(0..<0, 4..<5)], unstaged: [hunk(4..<5, 4..<5)])),
        DiffLayers.Segment(head: 0..<0, index: 5..<10, worktree: 5..<10, kind: .staged),
      ])

    // AM: 10 行追加ステージ、4 行目の前に 2 行挿入 → 重なりにならず .staged / .unstaged / .staged に分割
    let inserted = DiffLayers.merge(
      staged: [hunk(0..<0, 0..<10)], unstaged: [hunk(4..<4, 4..<6)])
    XCTAssertEqual(
      inserted,
      [
        DiffLayers.Segment(head: 0..<0, index: 0..<4, worktree: 0..<4, kind: .staged),
        DiffLayers.Segment(head: 0..<0, index: 4..<4, worktree: 4..<6, kind: .unstaged),
        DiffLayers.Segment(head: 0..<0, index: 4..<10, worktree: 6..<12, kind: .staged),
      ])

    // 純粋追加ブロック末尾と後続既存行をまたぐ編集
    let straddlingTail = DiffLayers.merge(
      staged: [hunk(5..<5, 5..<10)], unstaged: [hunk(8..<12, 8..<11)])
    XCTAssertEqual(
      straddlingTail,
      [
        DiffLayers.Segment(head: 5..<5, index: 5..<8, worktree: 5..<8, kind: .staged),
        DiffLayers.Segment(
          head: 5..<7, index: 8..<12, worktree: 8..<11,
          kind: .overlap(staged: [hunk(5..<5, 8..<10)], unstaged: [hunk(8..<12, 8..<11)])),
      ])

    // 手前既存行と純粋追加ブロック先頭をまたぐ編集
    let straddlingHead = DiffLayers.merge(
      staged: [hunk(5..<5, 5..<10)], unstaged: [hunk(3..<7, 3..<6)])
    XCTAssertEqual(
      straddlingHead,
      [
        DiffLayers.Segment(
          head: 3..<5, index: 3..<7, worktree: 3..<6,
          kind: .overlap(staged: [hunk(5..<5, 5..<7)], unstaged: [hunk(3..<7, 3..<6)])),
        DiffLayers.Segment(head: 5..<5, index: 7..<10, worktree: 6..<9, kind: .staged),
      ])
  }

  /// 複数行の部分重なり・連鎖する推移閉包・ファイル単位の重なり（`AD`・`DU`・`MD`）。
  func testPartialMultiLineAndFileLevelOverlaps() {
    // 複数行の部分重なり（間に文脈行が残る 2 ハンク）
    let s = hunk(2..<6, 2..<6)
    let u1 = hunk(2..<3, 2..<3)
    let u2 = hunk(5..<6, 5..<6)
    XCTAssertEqual(
      DiffLayers.merge(staged: [s], unstaged: [u1, u2]),
      [
        DiffLayers.Segment(
          head: 2..<6, index: 2..<6, worktree: 2..<6,
          kind: .overlap(staged: [s], unstaged: [u1, u2]))
      ])

    // 連鎖する推移閉包（s1 ↔ u1 ↔ s2 ↔ u2）
    let chainS = [hunk(0..<3, 0..<3), hunk(4..<7, 4..<7)]
    let chainU = [hunk(2..<5, 2..<5), hunk(6..<9, 6..<8)]
    XCTAssertEqual(
      DiffLayers.merge(staged: chainS, unstaged: chainU),
      [
        DiffLayers.Segment(
          head: 0..<9, index: 0..<9, worktree: 0..<8,
          kind: .overlap(staged: chainS, unstaged: chainU))
      ])

    // AD: 新規 5 行ステージ、手元削除
    XCTAssertEqual(
      DiffLayers.merge(staged: [hunk(0..<0, 0..<5)], unstaged: [hunk(0..<5, 0..<0)]),
      [
        DiffLayers.Segment(
          head: 0..<0, index: 0..<5, worktree: 0..<0,
          kind: .overlap(staged: [hunk(0..<0, 0..<5)], unstaged: [hunk(0..<5, 0..<0)]))
      ])

    // DU: 4 行削除ステージ、手元で 6 行再作成
    XCTAssertEqual(
      DiffLayers.merge(staged: [hunk(0..<4, 0..<0)], unstaged: [hunk(0..<0, 0..<6)]),
      [
        DiffLayers.Segment(
          head: 0..<4, index: 0..<0, worktree: 0..<6,
          kind: .overlap(staged: [hunk(0..<4, 0..<0)], unstaged: [hunk(0..<0, 0..<6)]))
      ])

    // MD: 4 行中 2 行目を変更ステージ、手元で全行削除
    XCTAssertEqual(
      DiffLayers.merge(staged: [hunk(1..<2, 1..<2)], unstaged: [hunk(0..<4, 0..<0)]),
      [
        DiffLayers.Segment(
          head: 0..<4, index: 0..<4, worktree: 0..<0,
          kind: .overlap(staged: [hunk(1..<2, 1..<2)], unstaged: [hunk(0..<4, 0..<0)]))
      ])
  }

  /// 置換（非純粋追加）の厳密内部への純粋挿入は分割されず `.overlap` になり、複数純粋追加を 1 つの大未ステージハンクが跨ぐときは
  /// 内側を 1 つの `.overlap` へまとめて外側だけ `.staged` として残す。
  func testReplacementInnerInsertionAndMultiPureAddOverlap() {
    let rep = hunk(1..<3, 1..<4)
    let innerIns = hunk(2..<2, 2..<3)
    XCTAssertEqual(
      DiffLayers.merge(staged: [rep], unstaged: [innerIns]),
      [
        DiffLayers.Segment(
          head: 1..<3, index: 1..<4, worktree: 1..<5,
          kind: .overlap(staged: [rep], unstaged: [innerIns]))
      ])

    let add1 = hunk(1..<1, 1..<4)
    let add2 = hunk(2..<2, 5..<8)
    let wide = hunk(3..<6, 3..<4)
    XCTAssertEqual(
      DiffLayers.merge(staged: [add1, add2], unstaged: [wide]),
      [
        DiffLayers.Segment(head: 1..<1, index: 1..<3, worktree: 1..<3, kind: .staged),
        DiffLayers.Segment(
          head: 1..<2, index: 3..<6, worktree: 3..<4,
          kind: .overlap(staged: [hunk(1..<1, 3..<4), hunk(2..<2, 5..<6)], unstaged: [wide])),
        DiffLayers.Segment(head: 2..<2, index: 6..<8, worktree: 4..<6, kind: .staged),
      ])
  }

  /// ランダムな 3 版（HEAD・index・作業ツリー）の実 `LineDiff` 出力に対して、昇順・非重複・隙間整合・
  /// セグメント外テキスト一致・元ハンク完全保存の不変条件を検証する。
  func testRandomThreeWayDiffsSatisfyInvariants() {
    var rng = SplitMix(seed: 42)
    let vocab = ["a", "b", "c", "d", "e", "f"]
    func makeLines() -> [String] {
      (0..<rng.next(below: 16)).map { _ in vocab[rng.next(below: vocab.count)] }
    }
    for _ in 0..<100 {
      let head = makeLines()
      let index = makeLines()
      let worktree = makeLines()
      let headRope = TextRope(head.map { $0 + "\n" }.joined())
      let indexRope = TextRope(index.map { $0 + "\n" }.joined())
      let workRope = TextRope(worktree.map { $0 + "\n" }.joined())
      let staged = LineDiff.hunks(old: headRope, new: indexRope, limit: EditorDiff.hunkLimit)
      let unstaged = LineDiff.hunks(old: indexRope, new: workRope, limit: EditorDiff.hunkLimit)
      let segments = DiffLayers.merge(staged: staged, unstaged: unstaged)
      verifyInvariants(
        segments,
        texts: ThreeTexts(head: head, index: index, work: worktree),
        original: (staged, unstaged),
        headLines: headRope.lineCount, workLines: workRope.lineCount)
    }
  }

  private struct ThreeTexts {
    let head: [String]
    let index: [String]
    let work: [String]
  }

  private func verifyInvariants(
    _ segments: [DiffLayers.Segment],
    texts: ThreeTexts,
    original: (staged: [LineHunk], unstaged: [LineHunk]),
    headLines: Int, workLines: Int
  ) {
    var prev = (h: 0, i: 0, w: 0)
    var outStaged: [LineHunk] = []
    var outUnstaged: [LineHunk] = []
    for seg in segments {
      let gapH = seg.head.lowerBound - prev.h
      let gapI = seg.index.lowerBound - prev.i
      let gapW = seg.worktree.lowerBound - prev.w
      XCTAssertGreaterThanOrEqual(gapH, 0)
      XCTAssertEqual(gapH, gapI, "セグメント間の HEAD と index の隙間が一致")
      XCTAssertEqual(gapI, gapW, "セグメント間の index と worktree の隙間が一致")
      for step in 0..<gapH where prev.h + step < texts.head.count {
        XCTAssertEqual(texts.head[prev.h + step], texts.index[prev.i + step], "セグメント外 HEAD==index")
        XCTAssertEqual(texts.index[prev.i + step], texts.work[prev.w + step], "セグメント外 index==work")
      }
      switch seg.kind {
      case .staged:
        appendCoalescingPureAdd(LineHunk(old: seg.head, new: seg.index), to: &outStaged)
      case .unstaged:
        outUnstaged.append(LineHunk(old: seg.index, new: seg.worktree))
      case .overlap(let sHunks, let uHunks):
        var (hPos, iPos) = (seg.head.lowerBound, seg.index.lowerBound)
        for s in sHunks {
          XCTAssertEqual(s.oldLines.lowerBound - hPos, s.newLines.lowerBound - iPos)
          (hPos, iPos) = (s.oldLines.upperBound, s.newLines.upperBound)
          appendCoalescingPureAdd(s, to: &outStaged)
        }
        XCTAssertEqual(seg.head.upperBound - hPos, seg.index.upperBound - iPos)
        var (iPos2, wPos) = (seg.index.lowerBound, seg.worktree.lowerBound)
        for u in uHunks {
          XCTAssertEqual(u.oldLines.lowerBound - iPos2, u.newLines.lowerBound - wPos)
          (iPos2, wPos) = (u.oldLines.upperBound, u.newLines.upperBound)
          outUnstaged.append(u)
        }
        XCTAssertEqual(seg.index.upperBound - iPos2, seg.worktree.upperBound - wPos)
      }
      prev = (seg.head.upperBound, seg.index.upperBound, seg.worktree.upperBound)
    }
    XCTAssertEqual(headLines - prev.h, workLines - prev.w, "末尾の未変更行数が一致")
    XCTAssertEqual(outStaged, original.staged, "分割片を再結合した staged ハンク列が元入力と完全一致")
    XCTAssertEqual(outUnstaged, original.unstaged, "出力された unstaged ハンク列が元入力と完全一致")
  }

  private func appendCoalescingPureAdd(_ hunk: LineHunk, to list: inout [LineHunk]) {
    if let last = list.last,
      last.oldLines.isEmpty, hunk.oldLines.isEmpty,
      last.oldLines.lowerBound == hunk.oldLines.lowerBound,
      last.newLines.upperBound == hunk.newLines.lowerBound
    {
      list[list.count - 1] = LineHunk(
        old: last.oldLines, new: last.newLines.lowerBound..<hunk.newLines.upperBound)
    } else {
      list.append(hunk)
    }
  }
}
