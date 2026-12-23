import XCTest

@testable import OrbeEditorCore

/// 行の対を選ぶときに、字を足しただけの語を探す量の上限。
extension LineComparisonTests {
  /// どの語にも字を足した行は、両側の語の数の積が上限の 64 までなら元の行と対になり、越えれば対にならない（似ていない行が続く大きな
  /// 書き換えで、裏の計算が長引き、diff の更新が待たされるのを防ぐ）。
  func testLinesOfExtendedWordsArePairedUpToTheLimit() {
    let cases = [
      (name: "8 語と 8 語（積 64）", words: 8, added: 0, pairs: 1),
      (name: "5 語と 13 語（積 65）", words: 5, added: 8, pairs: 0),
    ]
    for item in cases {
      let words = Array(repeating: "keyword", count: item.words)
      let added = Array(repeating: "a", count: item.added)
      let old = words.joined(separator: " ")
      let new = (words.map { $0 + "s" } + added).joined(separator: " ")
      let comparison = LineComparison(old: TextRope(old), new: TextRope(new), for: .diff)
      XCTAssertEqual(comparison.pairs.entries.count, item.pairs, item.name)
    }
  }
}
