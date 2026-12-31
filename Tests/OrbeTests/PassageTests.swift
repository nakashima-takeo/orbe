import Foundation
import OrbeTerminalWire
import XCTest

final class PassageTests: OrbeTestCase {
  func testOnlyControlCharactersAndSurroundingSpaceAreRemoved() {
    let passage = Passage("\n # 見出し\r\n\n\t- `a`\u{0}\u{1b}[31m\u{85}\n\n")

    XCTAssertEqual(passage?.text, "# 見出し\n\n\t- `a`[31m")
    XCTAssertEqual(passage?.truncated, false)
    for empty in ["", " \n\t", "\u{0}\u{1b}"] { XCTAssertNil(Passage(empty)) }
  }

  func testATextOverTheLimitEndsAtTheLastWholeScalar() {
    let limit = Passage.byteLimit
    for (text, expected, isTruncated) in [
      (String(repeating: "a", count: limit), limit, false),
      (String(repeating: "a", count: limit + 1), limit, true),
      ("a" + String(repeating: "あ", count: limit / 3 + 1), limit - 1, true),
      ("ab" + String(repeating: "👍", count: limit / 4), limit - 2, true),
      ("a" + String(repeating: "\u{301}", count: limit), limit - 1, true),
    ] {
      let passage = Passage(text)

      XCTAssertEqual(passage?.text.utf8.count, expected)
      XCTAssertEqual(passage?.truncated, isTruncated)
      XCTAssertTrue(
        passage.map { text.unicodeScalars.starts(with: $0.text.unicodeScalars) } == true)
    }
  }

  func testAReceivedPassageKeepsTheSameRules() throws {
    func decode(_ object: [String: Any]) throws -> Passage {
      try JSONDecoder().decode(
        Passage.self, from: JSONSerialization.data(withJSONObject: object))
    }
    let long = String(repeating: "a", count: Passage.byteLimit + 1)

    XCTAssertEqual(try decode(["text": "a\u{1b}[2J", "truncated": false]), Passage("a[2J"))
    XCTAssertEqual(try decode(["text": "a", "truncated": true]), Passage("a", truncated: true))
    XCTAssertEqual(try decode(["text": "a"]), Passage("a"))
    XCTAssertEqual(try decode(["text": long, "truncated": false]), Passage(long))
    for unusable in [["text": " "], ["text": 1], [:]] as [[String: Any]] {
      XCTAssertThrowsError(try decode(unusable), "\(unusable)")
    }
  }

  func testTheLargestReportsFitTheLimitTogether() throws {
    let largest = String(repeating: "\"", count: Passage.byteLimit * 2)
    let prompt = AgentHookReport(agent: "claude", state: "working", prompt: largest)
    let response = AgentHookReport(agent: "claude", state: "done", response: largest)

    XCTAssertGreaterThan(prompt.bytes.count, Passage.byteLimit * 2, "前提: 記号は 2 バイトになる")
    XCTAssertLessThan(prompt.bytes.count + response.bytes.count, AgentHookReport.sizeLimit)
  }

  func testQuestionsAreCarriedOnlyWhenAllOfThemFit() throws {
    typealias Question = AgentHookReport.Question
    let long = String(repeating: "a", count: 2000)
    let sanitized = try XCTUnwrap(
      Question.sanitized([
        Question(question: long, options: ["\u{1b}", " 青 "], multiSelect: true)
      ]))
    XCTAssertEqual(
      sanitized,
      [
        Question(
          question: String(long.prefix(1000)), options: ["", "青"], multiSelect: true)
      ], "選択肢の順番は、変えない")

    let many = Array(
      repeating: Question(question: long, options: [], multiSelect: false), count: 150)
    XCTAssertNil(Question.sanitized(many))
    XCTAssertNil(Question.sanitized([]))
    let most = try XCTUnwrap(Question.sanitized(Array(many.prefix(120))))
    let report = AgentHookReport(agent: "agy", state: "waiting", questions: most)
    XCTAssertLessThan(report.bytes.count, AgentHookReport.sizeLimit)
  }
}
