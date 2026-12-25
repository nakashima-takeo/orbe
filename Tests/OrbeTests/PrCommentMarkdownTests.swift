import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

@MainActor
final class PrCommentMarkdownTests: OrbeTestCase {
  func testInlineStylesBecomeStylesOfOneParagraph() throws {
    let blocks = PrCommentMarkdown.blocks("**太字** と `code` と ~~消す~~ と [リンク](https://example.com/a)")
    XCTAssertEqual(blocks.count, 1)
    let block = try XCTUnwrap(blocks.first)
    XCTAssertEqual(block.text.string, "太字 と code と 消す と リンク")
    let styles = block.text.styles
    XCTAssertEqual(styles[0].font, Theme.Typography.editorPrThreadBodyStrong as CTFont)
    let code = try XCTUnwrap(styles.firstIndex { $0.leadingPadding > 0 })
    XCTAssertEqual(styles[code].font, Theme.Typography.editorPrThreadCode as CTFont)
    XCTAssertEqual(styles[code].length, 4)
    XCTAssertEqual(block.strikes.count, 1)
    XCTAssertEqual(block.links.values.first, URL(string: "https://example.com/a"))
  }

  func testBlocksCarryIndentMarkersAndQuoteBars() {
    let blocks = PrCommentMarkdown.blocks(
      """
      - 一つ目
      - 二つ目

      3. 三
      4. 四

      > 引用

      ```swift
      let a = 1
      ```
      """)
    XCTAssertEqual(blocks.map { $0.markers.map(\.text) }, [["•"], ["•"], ["3."], ["4."], [], []])
    XCTAssertEqual(blocks[0].indent, Theme.Layout.editorPrBodyListIndent)
    XCTAssertEqual(blocks[4].quoteBars.map(\.x), [0])
    XCTAssertEqual(blocks[4].text.string, "引用")
    XCTAssertEqual(blocks[5].kind, .code)
    XCTAssertEqual(blocks[5].text.string, "let a = 1")
  }

  func testUnsupportedSyntaxKeepsItsWrittenText() {
    let table = "| a | b |\n| - | - |\n| 1 | 2 |"
    XCTAssertEqual(PrCommentMarkdown.blocks(table).map(\.text.string), [table])
    XCTAssertEqual(
      PrCommentMarkdown.blocks("| a | b |\r\n| - | - |\r\n| 1 | 2 |").map(\.text.string), [table],
      "CRLF の表も同じ字")
    XCTAssertEqual(
      PrCommentMarkdown.blocks("説明の段落\n\n" + table).map(\.text.string), ["説明の段落", table])
    XCTAssertEqual(
      PrCommentMarkdown.blocks("前 <b>太</b> 後").map(\.text.string), ["前 <b>太</b> 後"])
    XCTAssertEqual(
      PrCommentMarkdown.blocks("画像 ![図](https://example.com/a.png) の後").map(\.text.string),
      ["画像 ![図](https://example.com/a.png) の後"])
  }

  func testHTMLCommentsAreLeftOut() {
    XCTAssertEqual(
      PrCommentMarkdown.blocks("## 概要\n<!-- 変更の説明 -->\n\n本文\n\n<!--\n複数行\n-->").map(\.text.string),
      ["概要", "本文"])
    XCTAssertEqual(
      PrCommentMarkdown.blocks("<details>\n<!-- 隠す -->\n<summary>要約</summary>").map(\.text.string),
      ["<details>\n<summary>要約</summary>"])
    XCTAssertEqual(PrCommentMarkdown.blocks("前 <!-- 注 --> 後").map(\.text.string), ["前  後"])
    XCTAssertEqual(PrCommentMarkdown.blocks("前\n\n<!-- 閉じない\n\n後").map(\.text.string), ["前"])
  }

  func testASuggestionFenceBecomesASuggestionBlock() {
    let blocks = PrCommentMarkdown.blocks(
      "直すなら\n\n```suggestion\nlet b = 2\nlet c = 3\n```\n\n> ```suggestion\n> ```\n\n```swift\nlet a = 1\n```"
    )
    XCTAssertEqual(
      blocks.map(\.kind),
      [.text, .suggestion(deletes: false), .suggestion(deletes: true), .code])
    XCTAssertEqual(blocks[1].text.string, "let b = 2\nlet c = 3")
    XCTAssertEqual(blocks[2].text.string, "")
    XCTAssertEqual(blocks[2].quoteBars.count, 1, "引用の中の提案は、引用の線を持つ")
    XCTAssertEqual(
      PrCommentMarkdown.blocks("```suggestion\n\n```").map(\.kind), [.suggestion(deletes: false)],
      "空の 1 行に直す提案は、行を消す提案と分ける")
  }

  func testWrittenPunctuationAndSingleLineBreaksStayAsWritten() {
    XCTAssertEqual(
      PrCommentMarkdown.blocks("a -- b --- c \"d\" 'e' ... git push --force").map(\.text.string),
      ["a -- b --- c \"d\" 'e' ... git push --force"])
    XCTAssertEqual(PrCommentMarkdown.blocks("一行目\n二行目").map(\.text.string), ["一行目\n二行目"])
  }

  func testDeeplyNestedQuotesDoNotCrashAndStopIndentingAtTheLimit() {
    let blocks = PrCommentMarkdown.blocks(String(repeating: ">", count: 20_000) + " 深い")
    XCTAssertEqual(blocks.map(\.text.string), ["深い"])
    XCTAssertEqual(blocks.first?.quoteBars.count, PrCommentMarkdown.maxDepth)
  }

  func testOnlyWebAndMailDestinationsBecomeLinks() {
    XCTAssertTrue(
      PrCommentMarkdown.blocks("[計算機](file:///Applications/Calculator.app)")[0].links.isEmpty)
    XCTAssertTrue(PrCommentMarkdown.blocks("[x](myapp://open)")[0].links.isEmpty)
    let bare = PrCommentMarkdown.blocks("見て https://example.com/a. と `https://example.com/b`")[0]
    XCTAssertEqual(Array(bare.links.values), [URL(string: "https://example.com/a")!])
    XCTAssertEqual(
      Array(PrCommentMarkdown.blocks("[連絡](mailto:a@example.com)")[0].links.values),
      [URL(string: "mailto:a@example.com")!])
    XCTAssertTrue(
      PrCommentMarkdown.blocks("見て https://example.com/\u{202E}a")[0].links.isEmpty,
      "本文に直接書いた URL も明示のリンクと同じ判定で、危ない字を含めば押せない")
    let bareFile = PrCommentMarkdown.blocks("見て file:///etc/hosts です")[0]
    XCTAssertTrue(bareFile.links.isEmpty, "本文に直接書いた file:// はリンク化しない")
    XCTAssertEqual(bareFile.text.styles.count, 1, "file:// の前後で無駄なスタイルラン分割を生まない")
  }

  func testTaskItemsKeepTheirWrittenText() {
    XCTAssertEqual(
      PrCommentMarkdown.blocks("- [ ] 未\n- [X] 済\n- [ ] 後で [x] と書く\n- [ ]").map(\.text.string),
      ["[ ] 未", "[X] 済", "[ ] 後で [x] と書く", "[ ]"])
  }

  func testAListDeeperThanTheLimitKeepsItsMarkerOffTheText() throws {
    let source = (0...PrCommentMarkdown.maxDepth).map {
      String(repeating: "  ", count: $0) + "- 段\($0)"
    }.joined(separator: "\n")
    let deepest = try XCTUnwrap(PrCommentMarkdown.blocks(source).last)
    let marker = try XCTUnwrap(deepest.markers.last)
    let width = NSAttributedString(
      string: marker.text, attributes: [.font: Theme.Typography.editorPrThreadBody]
    ).size().width
    XCTAssertLessThanOrEqual(marker.x + width, deepest.indent)
  }

  func testUnsupportedSyntaxInsideContainersKeepsItsWrittenText() {
    XCTAssertEqual(
      PrCommentMarkdown.blocks("> | a | b |\n> | - | - |\n> | 1 | 2 |").map(\.text.string),
      ["| a | b |\n| - | - |\n| 1 | 2 |"])
    XCTAssertEqual(
      PrCommentMarkdown.blocks("- 項目\n![図](https://example.com/a.png) 後").map(\.text.string),
      ["項目\n![図](https://example.com/a.png) 後"])
    XCTAssertEqual(
      PrCommentMarkdown.blocks("> 前\n<br> 後").map(\.text.string), ["前\n<br> 後"])
  }

  func testQuoteBarsKnowWhichQuoteTheyBelongTo() {
    let one = PrCommentMarkdown.blocks("> 一\n>\n> 二")
    XCTAssertEqual(one.map(\.quoteBars), [one[0].quoteBars, one[0].quoteBars])
    let two = PrCommentMarkdown.blocks("> 一\n\n> 二")
    XCTAssertNotEqual(two[0].quoteBars, two[1].quoteBars)
  }

  func testListMarkersStayAtTheirItemsAndNumbersAlignRight() {
    let nested = PrCommentMarkdown.blocks("- - a\n- b")
    XCTAssertEqual(nested[0].markers.map(\.text), ["•", "•"])
    XCTAssertEqual(nested[0].markers.map(\.x), [0, Theme.Layout.editorPrBodyListIndent])
    XCTAssertEqual(PrCommentMarkdown.blocks("- > 引用\n- b").map { $0.markers.map(\.x) }, [[0], [0]])
    let numbered = PrCommentMarkdown.blocks("9. 九\n10. 十")
    let rights = numbered.map { block in
      block.markers[0].x
        + ZoneTextLayout.width([
          ZoneTextRun(
            block.markers[0].text, font: Theme.Typography.editorPrThreadBody, color: .clear)
        ])
    }
    XCTAssertEqual(rights[0], rights[1], accuracy: 0.01)
    XCTAssertEqual(numbered[0].indent, numbered[1].indent)
    XCTAssertGreaterThanOrEqual(
      numbered[0].indent - rights[0], Theme.Layout.editorPrBodyListMarkerGap - 0.01)
  }

  func testRawSyntaxStartsAtItsOwnLine() {
    XCTAssertEqual(
      PrCommentMarkdown.blocks("- | a | b |\n  | - | - |").map(\.text.string),
      ["| a | b |\n| - | - |"])
    XCTAssertEqual(PrCommentMarkdown.blocks("- ***").map(\.text.string), ["***"])
    XCTAssertEqual(
      PrCommentMarkdown.blocks("説明\n| a | b |\n| - | - |\n| 1 | 2 |").map(\.text.string),
      ["説明", "| a | b |\n| - | - |\n| 1 | 2 |"])
  }

  func testFootnotesKeepTheirWrittenText() {
    let texts = { (source: String) in PrCommentMarkdown.blocks(source).map(\.text.string) }
    XCTAssertEqual(texts("本文[^1]\n\n[^1]: 注"), ["本文[^1]", "[^1]: 注"])
    XCTAssertEqual(texts("本文[^note]\n\n[^note]: 注"), ["本文[^note]", "[^note]: 注"])
    XCTAssertEqual(
      texts("A[^2] B[^1]\n\n[^1]: one\n[^2]: two"), ["A[^2] B[^1]", "[^2]: two", "[^1]: one"])
    XCTAssertEqual(texts("[^1]: 注\n\n後\n\n本文[^1]\n"), ["後", "本文[^1]", "[^1]: 注"])
    XCTAssertEqual(texts("A[^1]\r\n\r\n[^1]: one\r\n\r\nB"), ["A[^1]", "B", "[^1]: one"], "CRLF")
    XCTAssertEqual(texts("A[^1]\r\r[^1]: one\r\rB"), ["A[^1]", "B", "[^1]: one"], "CR だけの改行")
  }

  func testNumbersAlignToTheWidestNumber() {
    let blocks = PrCommentMarkdown.blocks("10. a\n11. b")
    let rights = blocks.map { block in
      block.markers[0].x
        + ZoneTextLayout.width([
          ZoneTextRun(
            block.markers[0].text, font: Theme.Typography.editorPrThreadBody, color: .clear)
        ])
    }
    XCTAssertEqual(rights[0], rights[1], accuracy: 0.01)
    XCTAssertGreaterThanOrEqual(
      blocks[0].indent - rights[0], Theme.Layout.editorPrBodyListMarkerGap - 0.01)
  }
}
