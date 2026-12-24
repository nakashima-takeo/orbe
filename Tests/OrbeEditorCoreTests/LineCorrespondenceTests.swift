import XCTest

@testable import OrbeEditorCore

/// 書き換え前後の行の対応（`LineCorrespondence`）。壊れると、インラインの diff の行の並びと、選んだ行をステージした本文とで行の順が
/// 食い違い、余りの区間で数える位置が別の行を指す。
final class LineCorrespondenceTests: XCTestCase {
  /// 区間の中は新しい側の順に並び、連続する対は 1 つにまとまり、対の間・前・後の残りは余りの区間になる。
  func testBlocksFollowTheNewSideAndLeaveTheUnpairedLinesAsRemainders() {
    let hunk = LineHunk(old: 2..<9, new: 2..<8)
    let correspondence = LineCorrespondence(
      hunks: [LineHunk(old: 0..<1, new: 0..<1), hunk, LineHunk(old: 12..<12, new: 11..<13)],
      pairs: [
        LinePair(old: 0, new: 0), LinePair(old: 3, new: 2), LinePair(old: 4, new: 3),
        LinePair(old: 5, new: 5), LinePair(old: 8, new: 6),
      ])
    XCTAssertEqual(
      Array(correspondence.blocks(in: hunk)),
      [
        .remainder(LineHunk(old: 2..<3, new: 2..<2)),
        .pairs(old: 3..<5, new: 2..<4),
        .remainder(LineHunk(old: 5..<5, new: 4..<5)),
        .pairs(old: 5..<6, new: 5..<6),
        .remainder(LineHunk(old: 6..<8, new: 6..<6)),
        .pairs(old: 8..<9, new: 6..<7),
        .remainder(LineHunk(old: 9..<9, new: 7..<8)),
      ])
    XCTAssertEqual(
      correspondence.remainders,
      [
        LineHunk(old: 2..<3, new: 2..<2), LineHunk(old: 5..<5, new: 4..<5),
        LineHunk(old: 6..<8, new: 6..<6), LineHunk(old: 9..<9, new: 7..<8),
        LineHunk(old: 12..<12, new: 11..<13),
      ], "対だけの区間は余りを持たず、対の無い区間はそのまま余りになる")
  }
}
