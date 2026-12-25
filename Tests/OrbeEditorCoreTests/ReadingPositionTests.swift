import OrbeEditorCore
import XCTest

final class ReadingPositionTests: XCTestCase {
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

  func testThePlaceAfterTheLastLineStaysAfterTheLastLine() {
    let (old, new) = (TextRope("a\nb"), TextRope("x\na\nb"))
    XCTAssertEqual(
      ReadingPosition(offset: old.length + 1, rows: -1).moved(from: old, to: new),
      ReadingPosition(offset: new.length + 1, rows: -1))
  }
}
