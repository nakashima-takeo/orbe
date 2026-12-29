import Foundation
import XCTest

@testable import OrbeEditorCore

final class LineMatchesTests: XCTestCase {
  private func regex(_ pattern: String) throws -> NSRegularExpression {
    try NSRegularExpression(pattern: pattern)
  }

  func testEmptyMatchesAreNotCounted() throws {
    XCTAssertEqual(LineMatches.ranges(of: try regex("x*"), in: "abc"), [])
    XCTAssertEqual(
      LineMatches.ranges(of: try regex("a*"), in: "baab"), [NSRange(location: 1, length: 2)])
  }

  func testCarriageReturnIsMatchedButNotShown() throws {
    let found = try XCTUnwrap(
      LineMatches.matches(of: try regex("(?i)foo$"), inLine: "a FOO\r", row: 4))
    XCTAssertEqual(found.map(\.line), [4])
    XCTAssertEqual(found.map(\.column), [NSRange(location: 2, length: 3)])
    XCTAssertEqual(found.first?.preview, SearchPreview(before: "a ", match: "FOO", after: ""))
  }

  func testSearchingTextGivesRowsColumnsAndDocumentRanges() throws {
    let text = TextRope("foo\r\nbar foo\n\n😀foo")
    let found = try XCTUnwrap(LineMatches.search(text, try regex("foo"), limit: .max))
    XCTAssertEqual(found.matches.map(\.line), [0, 1, 3])
    XCTAssertEqual(found.matches.map(\.column.location), [0, 4, 2])
    XCTAssertEqual(
      found.ranges,
      [
        NSRange(location: 0, length: 3), NSRange(location: 9, length: 3),
        NSRange(location: 16, length: 3),
      ])
    for range in found.ranges { XCTAssertEqual(text.substring(range), "foo") }
  }

  func testSearchingTextStopsAtTheLimit() throws {
    let text = TextRope(String(repeating: "x x\n", count: 10))
    let found = try XCTUnwrap(LineMatches.search(text, try regex("x"), limit: 5))
    XCTAssertEqual(found.matches.count, 5)
    XCTAssertEqual(found.ranges.count, 5)
    XCTAssertEqual(found.matches.map(\.line), [0, 0, 1, 1, 2])
  }

  func testCancelledSearchReturnsNothing() throws {
    let text = TextRope(String(repeating: "x\n", count: 1000))
    XCTAssertNil(LineMatches.search(text, try regex("x"), limit: .max, isCancelled: { true }))

    var polls = 0
    let catastrophic = try regex("(a+)+b")
    let line = String(repeating: "a", count: 40) as NSString
    XCTAssertNil(
      LineMatches.ranges(of: catastrophic, in: line) {
        polls += 1
        return polls > 3
      },
      "指数時間に落ちる式でも行の途中で止まる")
  }
}
