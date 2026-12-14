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
