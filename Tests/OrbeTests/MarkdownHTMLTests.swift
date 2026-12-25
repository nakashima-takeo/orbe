import XCTest

@testable import Orbe

final class MarkdownHTMLTests: OrbeTestCase {
  func testOnlyClosedFrontMatterIsHidden() {
    let closed = MarkdownHTML(
      "---\r\ntitle: 設定\r\ntags:\r\n  - 設定\r\n- 設定\r\n---\r\n\r\n本文\r\n"
    ).html
    XCTAssertFalse(closed.contains("設定"), closed)
    XCTAssertTrue(closed.contains("本文"), closed)

    let unclosed = MarkdownHTML("---\n\n前の段落\n\n後の段落\n").html
    XCTAssertTrue(unclosed.contains("前の段落"), unclosed)
    XCTAssertTrue(unclosed.contains("後の段落"), unclosed)

    for text in ["---\n\n# 計画\n\n本文\n\n---\n", "---\n# 計画\n本文\n\n---\n"] {
      let ruled = MarkdownHTML(text).html
      XCTAssertTrue(ruled.contains("計画"), ruled)
      XCTAssertTrue(ruled.contains("本文"), ruled)
    }
  }

  func testFootnotesStayAsWritten() {
    let html = MarkdownHTML("本文[^1]の続き\n\n[^1]: 脚注の説明\n").html
    XCTAssertTrue(html.contains("本文[^1]の続き"), html)
    XCTAssertTrue(html.contains("[^1]: 脚注の説明"), html)
  }

  func testHTMLInAlternativeTextStaysAsWritten() {
    let html = MarkdownHTML("![<b>図</b>の説明](a.png)\n").html
    XCTAssertTrue(html.contains("alt=\"&lt;b&gt;図&lt;/b&gt;の説明\""), html)
  }

  func testAColumnOutsideTheLineBecomesTheEndOfTheLine() {
    let lines = MarkdownHTML("前の行\n後の行\n").lines
    XCTAssertEqual(lines.offset(at: MarkdownLines.Point(line: 2, column: .max)), 7)
  }

  func testATaskIsDoneOnlyByItsOwnMark() {
    let undone = MarkdownHTML("- [ ] `[x]` を付ける\n").html
    XCTAssertTrue(undone.contains("type=\"checkbox\""), undone)
    XCTAssertFalse(undone.contains("checked"), undone)
    let done = MarkdownHTML("- [x] 済んだ作業\n").html
    XCTAssertTrue(done.contains("checked"), done)
  }
}
