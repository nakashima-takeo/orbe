import XCTest

@testable import OrbeEditorCore

extension LineComparisonTests {
  func testLinesOfExtendedWordsArePairedUpToTheLimit() {
    let cases = [
      (name: "6 語と 6 語（積 36）", words: 6, added: 0, pairs: 1),
      (name: "1 語と 37 語（積 37）", words: 1, added: 36, pairs: 0),
    ]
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
