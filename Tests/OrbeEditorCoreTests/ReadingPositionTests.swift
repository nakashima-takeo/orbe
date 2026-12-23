import OrbeEditorCore
import XCTest

/// 読んでいた所の引き当て——本文が変わった後も、同じ字を指す。
///
/// 壊れると何が起きるか。エージェントが文書を書き換えるたびに、読んでいた所が別の行へ飛ぶ。
final class ReadingPositionTests: XCTestCase {
  /// 3 行目の「this」を読んでいる間に、その行か、上の行が変わる。
  func testThePlaceStaysOnTheTextBeingRead() {
    let old = "a\nb\nread this\nd\n"
    let place = ReadingPosition(offset: 9, rows: 1)
    let cases: [String: (new: String, expected: ReadingPosition)] = [
      "上に行が増える": ("a\nx\ny\nb\nread this\nd\n", ReadingPosition(offset: 13, rows: 1)),
      "読んでいる字より前が変わる": ("a\nb\nplease read this\nd\n", ReadingPosition(offset: 16, rows: 1)),
      "読んでいる字から後が変わる": ("a\nb\nread that\nd\n", ReadingPosition(offset: 9, rows: 1)),
      "行ごと消えれば、次の行の頭": ("a\nb\nd\n", ReadingPosition(offset: 4)),
    ]
    for (message, item) in cases {
      let moved = place.moved(from: TextRope(old), to: TextRope(item.new))
      XCTAssertEqual(moved, item.expected, message)
    }
  }

  /// 読んでいる所の前と後ろの、遠く離れた行が一緒に変わっても、同じ行を指す。
  func testThePlaceStaysBetweenChangesFarApart() {
    let lines = (0..<2_000).map { "line \($0)" }
    var changed = lines
    changed[1_900] = "changed"
    changed.insert(contentsOf: ["added", "added", "added"], at: 100)
    let (old, new) = (
      TextRope(lines.joined(separator: "\n")), TextRope(changed.joined(separator: "\n"))
    )
    XCTAssertEqual(
      ReadingPosition(offset: old.lineStart(1_000)).moved(from: old, to: new),
      ReadingPosition(offset: new.lineStart(1_003)))
  }

  /// 最終行の後の差し込みの中を読んでいれば、本文が変わっても最終行の後に留まる。
  func testThePlaceAfterTheLastLineStaysAfterTheLastLine() {
    let (old, new) = (TextRope("a\nb"), TextRope("x\na\nb"))
    XCTAssertEqual(
      ReadingPosition(offset: old.length + 1, rows: -1).moved(from: old, to: new),
      ReadingPosition(offset: new.length + 1, rows: -1))
  }
}
