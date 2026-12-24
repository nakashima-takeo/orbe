import XCTest

@testable import OrbeEditorCore

/// 行の対を選ぶときに、字を足しただけの語を探す量の上限。
extension LineComparisonTests {
  /// どの語にも字を足した行は、両側の語の数の積が上限の 36 までなら元の行と対になり、越えれば対にならない（似ていない行が続く大きな
  /// 書き換えで、裏の計算が長引き、diff の更新が待たされるのを防ぐ）。
  func testLinesOfExtendedWordsArePairedUpToTheLimit() {
    let cases = [
      (name: "6 語と 6 語（積 36）", words: 6, added: 0, pairs: 1),
      (name: "1 語と 37 語（積 37）", words: 1, added: 36, pairs: 0),
    ]
    // 足す 1 字の語の数が増えても、残る字の割合が対にする基準に届く長さの語。行末の数字は、どちらの行の字も相手の行に
    // すべては残らないように変える（字を足しただけの行は、語の数に依らず対になる）。
    let word = String(repeating: "k", count: 40)
    for item in cases {
      let words = Array(repeating: word, count: item.words)
      let added = Array(repeating: "a", count: item.added)
      let old = (words + ["1"]).joined(separator: " ")
      let new = (words.map { $0 + "s" } + added + ["2"]).joined(separator: " ")
      let comparison = LineComparison(old: TextRope(old), new: TextRope(new), for: .diff)
      XCTAssertEqual(comparison.pairs.entries.count, item.pairs, item.name)
    }
  }
}
