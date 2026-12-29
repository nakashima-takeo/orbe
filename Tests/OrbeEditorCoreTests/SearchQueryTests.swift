import Foundation
import XCTest

@testable import OrbeEditorCore

final class SearchQueryTests: XCTestCase {
  private func matches(_ query: SearchQuery, _ text: String) throws -> [NSRange] {
    let regex = try query.compiled().regex
    return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
      .map(\.range)
  }

  func testPlainTextIsSearchedLiterally() throws {
    let query = SearchQuery(pattern: #"a.b(c)[d]\e^$|*+?{2}"#)
    XCTAssertEqual(
      try matches(query, #"xa.b(c)[d]\e^$|*+?{2}"#), [NSRange(location: 1, length: 20)])
    XCTAssertEqual(try matches(query, #"axb(c)[d]\e^$|*+?{2}"#), [], "`.` は任意の字ではない")
  }

  func testCaseIsIgnoredByUnicodeUnlessMatchCaseIsOn() throws {
    XCTAssertEqual(
      try matches(SearchQuery(pattern: "ärger"), "ÄRGER ärger").count, 2, "既定は大小無視（ASCII の外も）")
    XCTAssertEqual(
      try matches(SearchQuery(pattern: "ärger", matchCase: true), "ÄRGER ärger"),
      [NSRange(location: 6, length: 5)])
  }

  func testWholeWordAddsBoundariesOnlyAtAsciiWordEnds() throws {
    let foo = SearchQuery(pattern: "foo", wholeWord: true)
    XCTAssertEqual(
      try matches(foo, "foo foobar barfoo foo."),
      [
        NSRange(location: 0, length: 3), NSRange(location: 18, length: 3),
      ])
    XCTAssertEqual(try matches(foo, "éfoo"), [], "足した境界は Unicode の単語の字で判定する")

    let japanese = SearchQuery(pattern: "日本", wholeWord: true)
    XCTAssertEqual(
      try matches(japanese, "日本語"), [NSRange(location: 0, length: 2)],
      "端が ASCII の単語の字でなければ境界を足さない（VS Code と同じ）")

    let dashed = SearchQuery(pattern: "-foo", wholeWord: true)
    XCTAssertEqual(
      try matches(dashed, "x-foo x-foobar"), [NSRange(location: 1, length: 4)], "先頭には足さず末尾にだけ足す")
  }

  func testRegexUsesTheIcuGrammarAndRejectsWhatItCannotCompile() throws {
    XCTAssertEqual(
      try matches(SearchQuery(pattern: #"f\w+"#, isRegex: true), "a foo fab"),
      [NSRange(location: 2, length: 3), NSRange(location: 6, length: 3)])
    XCTAssertEqual(
      try matches(SearchQuery(pattern: "fo+", wholeWord: true, isRegex: true), "foo fooo xfoo"),
      [NSRange(location: 0, length: 3), NSRange(location: 4, length: 4)], "正規表現にも単語単位が効く")
    XCTAssertThrowsError(try SearchQuery(pattern: "(", isRegex: true).compiled()) {
      XCTAssertEqual($0 as? SearchQuery.Invalid, SearchQuery.Invalid())
    }
    XCTAssertNoThrow(try SearchQuery(pattern: "(").compiled(), "正規表現でなければ字どおりに組める")
  }

  func testDecodingFillsUnreadableFieldsWithDefaults() throws {
    let json = #"{"pattern":"needle","matchCase":"bad","isRegex":true}"#
    XCTAssertEqual(
      try JSONDecoder().decode(SearchQuery.self, from: Data(json.utf8)),
      SearchQuery(pattern: "needle", isRegex: true))
  }
}
