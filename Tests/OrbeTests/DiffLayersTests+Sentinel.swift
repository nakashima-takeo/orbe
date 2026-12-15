import OrbeEditorCore
import XCTest

@testable import Orbe

/// 片側不在の末尾改行センチネル行に対する `DiffLayers.merge` の分割不変条件テスト。
extension DiffLayersTests {
  private struct SentinelCase {
    let name: String
    let index: String
    let work: String?
    let expectedKinds: [String]
  }

  /// 片側不在の末尾改行センチネル行だけが独立した `.staged` セグメントや `.overlap` 上段ハンクにならない。
  func testOneSidedTrailingNewlineSentinelNeverFormsEmptyStagedUnit() {
    let cases = [
      SentinelCase(name: "AM 末尾改行削除", index: "a\nb\n", work: "a\nb", expectedKinds: ["S", "O"]),
      SentinelCase(
        name: "AM 末尾改行あり追記", index: "a\nb\n", work: "a\nb\nc\n", expectedKinds: ["S", "O"]),
      SentinelCase(
        name: "AM 末尾改行なし追記", index: "a\nb\n", work: "a\nb\nc", expectedKinds: ["S", "O"]),
      SentinelCase(name: "AM 最終行編集", index: "a\nb\n", work: "a\nB\n", expectedKinds: ["S", "O"]),
      SentinelCase(name: "AM 1行末尾改行削除", index: "a\n", work: "a", expectedKinds: ["O"]),
      SentinelCase(name: "AM 1行末尾追記", index: "a\n", work: "a\nb\n", expectedKinds: ["O"]),
      SentinelCase(name: "AM 1行編集", index: "a\n", work: "A\n", expectedKinds: ["O"]),
      SentinelCase(name: "AD 全削除", index: "a\nb\n", work: nil, expectedKinds: ["O"]),
    ]
    for sample in cases { verifySentinelCase(sample) }

    // 100 行新規ファイルで末尾改行削除しても先頭 99 行は .staged のまま、最終行 99 + センチネル 100 だけが .overlap。
    let limit = LineDiff.Limit.edits(10_000)
    let bigIndex = (0..<100).map { "line\($0)\n" }.joined()
    let bigIndexRope = TextRope(bigIndex)
    let bigValid = DiffStage.ValidLines(old: nil, new: bigIndexRope)
    let bigSegs = DiffLayers.merge(
      staged: DiffRows.hunks(old: nil, new: bigIndexRope, limit: limit),
      unstaged: DiffRows.hunks(
        old: bigIndexRope, new: TextRope(String(bigIndex.dropLast())), limit: limit),
      stagedIndexValidLimit: bigValid.newLimit)
    XCTAssertEqual(bigSegs.count, 2)
    XCTAssertEqual(
      bigSegs[0], DiffLayers.Segment(head: 0..<0, index: 0..<99, worktree: 0..<99, kind: .staged))
    XCTAssertEqual(bigSegs[1].index, 99..<101)
    XCTAssertEqual(bigSegs[1].worktree, 99..<100)
  }

  private struct MultiLineAMCase {
    let name: String
    let index: String
    let work: String
    let expectedKinds: [String]
    let expectedProgress: DiffStageProgress
    let expectedUnstageLines: [Set<Int>]
  }

  /// `AM` の複数行編集・先頭行境界編集・空ファイル化で、`.overlap` 上段の偽分裂や未編集最終行の巻き込みを起こさず
  /// 正確な分割・解除対象行・進捗比を保つ。
  func testAMMultiLineAndBoundaryEditsPreserveSplitAndUpperOverlap() throws {
    let cases = [
      MultiLineAMCase(
        name: "AM 全2行編集", index: "a\nb\n", work: "A\nB\n", expectedKinds: ["O"],
        expectedProgress: DiffStageProgress(staged: 1, total: 2), expectedUnstageLines: [[0, 1]]),
      MultiLineAMCase(
        name: "AM 作業ツリー空ファイル化", index: "a\nb\n", work: "", expectedKinds: ["O"],
        expectedProgress: DiffStageProgress(staged: 1, total: 2), expectedUnstageLines: [[0, 1]]),
      MultiLineAMCase(
        name: "AM 3行中後半2行編集", index: "a\nb\nc\n", work: "a\nB\nC\n", expectedKinds: ["S", "O"],
        expectedProgress: DiffStageProgress(staged: 2, total: 3),
        expectedUnstageLines: [[0], [1, 2]]),
      MultiLineAMCase(
        name: "AM 2行中先頭1行編集", index: "a\nb\n", work: "A\nb\n", expectedKinds: ["O", "S"],
        expectedProgress: DiffStageProgress(staged: 2, total: 3),
        expectedUnstageLines: [[0], [1]]),
    ]
    for sample in cases { try verifyMultiLineAMCase(sample) }
  }

  private func verifyMultiLineAMCase(_ sample: MultiLineAMCase) throws {
    let limit = LineDiff.Limit.edits(10_000)
    let indexRope = TextRope(sample.index)
    let workRope = TextRope(sample.work)
    let stagedValid = DiffStage.ValidLines(old: nil, new: indexRope)
    let unstagedValid = DiffStage.ValidLines(old: indexRope, new: workRope)
    let segments = DiffLayers.merge(
      staged: DiffRows.hunks(old: nil, new: indexRope, limit: limit),
      unstaged: DiffRows.hunks(old: indexRope, new: workRope, limit: limit),
      stagedIndexValidLimit: stagedValid.newLimit)
    let kinds = segments.map { seg -> String in
      switch seg.kind {
      case .staged: "S"
      case .unstaged: "U"
      case .overlap: "O"
      }
    }
    XCTAssertEqual(kinds, sample.expectedKinds, sample.name)
    let overlap = try XCTUnwrap(
      segments.compactMap { seg -> [LineHunk]? in
        if case .overlap(let sHunks, _) = seg.kind { return sHunks }
        return nil
      }.first, sample.name)
    XCTAssertEqual(overlap.count, 1, "\(sample.name): .overlap 上段ハンクが偽分裂しない")
    XCTAssertEqual(
      DiffStage.stageProgress(
        segments: segments, stagedValid: stagedValid, unstagedValid: unstagedValid),
      sample.expectedProgress, sample.name)
    let mode = DiffStage.Mode.layered(stagedValid: stagedValid, unstagedValid: unstagedValid)
    let inlineBuilt = DiffRows.stagedLayeredInline(
      segments, new: DiffRows.Side(workRope), stage: .init(mode: mode, selection: nil))
    let sideBuilt = DiffRows.stagedLayeredSide(
      segments, old: DiffRows.Side(nil), new: DiffRows.Side(workRope),
      stage: .init(mode: mode, selection: nil))
    XCTAssertEqual(
      inlineBuilt.actions.filter { $0.operation == .unstage }.map(\.selection.newLines),
      sample.expectedUnstageLines, "\(sample.name): インライン解除対象行")
    XCTAssertEqual(
      sideBuilt.actions.filter { $0.operation == .unstage }.map(\.selection.newLines),
      sample.expectedUnstageLines, "\(sample.name): 並列解除対象行")
  }

  private func verifySentinelCase(_ sample: SentinelCase) {
    let limit = LineDiff.Limit.edits(10_000)
    let indexRope = TextRope(sample.index)
    let workRope = sample.work.map(TextRope.init)
    let stagedValid = DiffStage.ValidLines(old: nil, new: indexRope)
    let segments = DiffLayers.merge(
      staged: DiffRows.hunks(old: nil, new: indexRope, limit: limit),
      unstaged: DiffRows.hunks(old: indexRope, new: workRope, limit: limit),
      stagedIndexValidLimit: stagedValid.newLimit)
    let kinds = segments.map { seg -> String in
      switch seg.kind {
      case .staged: "S"
      case .unstaged: "U"
      case .overlap: "O"
      }
    }
    XCTAssertEqual(kinds, sample.expectedKinds, sample.name)
    for seg in segments {
      switch seg.kind {
      case .staged:
        XCTAssertTrue(
          DiffStage.hasValidLines(old: seg.head, new: seg.index, valid: stagedValid),
          "\(sample.name): 単独 .staged に有効行が 1 行以上")
      case .overlap(let sHunks, _):
        for sHunk in sHunks {
          XCTAssertTrue(
            DiffStage.hasValidLines(old: sHunk.oldLines, new: sHunk.newLines, valid: stagedValid),
            "\(sample.name): .overlap 上段に有効行が 1 行以上")
        }
      case .unstaged:
        break
      }
    }
  }
}
