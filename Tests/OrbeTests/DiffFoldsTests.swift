import OrbeEditorCore
import XCTest

@testable import Orbe

/// diff の畳みを導く純関数——未変更の区間から変更に接する側の 3 行を残し（ファイルの端の側は残さない）、開いた行と畳まない
/// 行を除いた 3 行以上の片を畳む。
///
/// 壊れると何が起きるか: 変更の前後の文脈が見えなくなる、帯を押しても開かない、PR のスレッドが付いた行が畳まれてスレッドが
/// 宙に浮く、1〜2 行のために帯が出る、左右の面で畳む行がずれる。
@MainActor
final class DiffFoldsTests: OrbeTestCase {
  private let old = DiffRows.Side(TextRope(String(repeating: "o\n", count: 39)))
  private let new = DiffRows.Side(TextRope(String(repeating: "n\n", count: 41)))
  /// 古い側 40 行・新しい側 42 行——削除 2 行と追加 4 行の区間（古い側 10 行目から）と、1 行の置き換え（古い側 25 行目）。
  private let hunks = [
    LineHunk(old: 10..<12, new: 10..<14), LineHunk(old: 25..<26, new: 27..<28),
  ]

  private func fold(_ old: Range<Int>, shift: Int) -> DiffFolds.Fold {
    DiffFolds.Fold(old: old, new: (old.lowerBound + shift)..<(old.upperBound + shift))
  }

  func testUnchangedLinesFoldKeepingThreeLinesNextToEachChange() {
    XCTAssertEqual(old.lines, 40, "前提")
    XCTAssertEqual(
      DiffFolds.folds(hunks, old: old, new: new, opened: IndexSet()),
      [fold(0..<7, shift: 0), fold(15..<22, shift: 2), fold(29..<40, shift: 2)],
      "先頭は変更の前の 3 行、間は前後の 3 行、末尾は変更の後の 3 行を残す")
  }

  func testOpenedAndKeptLinesStayUnfoldedAndShortPiecesAreNotFolded() {
    XCTAssertEqual(
      DiffFolds.folds(hunks, old: old, new: new, opened: IndexSet(integersIn: 15..<22)),
      [fold(0..<7, shift: 0), fold(29..<40, shift: 2)], "開いた区間は畳まない")
    XCTAssertEqual(
      DiffFolds.folds(
        hunks, old: old, new: new, opened: IndexSet(), kept: (IndexSet(), IndexSet(integer: 20))),
      [
        fold(0..<7, shift: 0), fold(15..<18, shift: 2), fold(19..<22, shift: 2),
        fold(29..<40, shift: 2),
      ],
      "新しい側の畳まない行（古い側の 18 行目に当たる）で割る")
    XCTAssertEqual(
      DiffFolds.folds(
        hunks, old: old, new: new, opened: IndexSet(), kept: (IndexSet(integer: 16), IndexSet())),
      [fold(0..<7, shift: 0), fold(17..<22, shift: 2), fold(29..<40, shift: 2)],
      "割った片が 3 行に満たなければ畳まない")
    let close = [LineHunk(old: 10..<11, new: 10..<11), LineHunk(old: 19..<20, new: 19..<20)]
    XCTAssertEqual(
      DiffFolds.folds(close, old: old, new: old, opened: IndexSet()),
      [fold(0..<7, shift: 0), fold(23..<40, shift: 0)], "変更の間の未変更行が 8 行なら、残りの 2 行は畳まない")
  }

  func testADiffWithoutChangesOrWithoutOneSideDoesNotFold() {
    XCTAssertEqual(DiffFolds.folds([], old: old, new: old, opened: IndexSet()), [])
    XCTAssertEqual(
      DiffFolds.folds(
        [LineHunk(old: 0..<0, new: 0..<42)], old: DiffRows.Side(nil), new: new, opened: IndexSet()),
      [])
  }
}
