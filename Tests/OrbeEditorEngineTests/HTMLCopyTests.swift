import Foundation
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

final class HTMLCopyTests: XCTestCase {
  func testHTMLPreservesCombiningSpecialCharactersWithoutTagOrAttributeBreakout() throws {
    let body =
      "<\u{0301}img src=x>\u{0308} &\u{0301}lt; \"\u{0301} '\u{FE0F} \u{0600}<script>\u{0600}& \u{0600}\""
    let fontFamily = "mono\"\u{0301} onmouseover=\"x\" '\u{0308} \u{0600}\"<>&"
    let rope = TextRope(body)
    let range = NSRange(location: 0, length: rope.length)
    var roles = RoleRuns(length: rope.length)
    _ = roles.replace(range, with: [HighlightSpan(range: range, role: .string)])
    let style = HTMLCopy.Style(
      text: "#cccccc", background: "#1f1f1f", roles: [.string: "#ce9178"],
      fontFamily: fontFamily, fontSize: 12, lineHeight: 18)

    let html = try XCTUnwrap(HTMLCopy.html(rope, range, roles: roles, style: style))
    let document = try XMLDocument(xmlString: html, options: [])
    let root = try XCTUnwrap(document.rootElement())
    XCTAssertEqual(root.name, "div")
    XCTAssertEqual(root.attributes?.map(\.name), ["style"], "fontFamily の結合文字付き引用符で属性脱出しない")
    let styleValue = try XCTUnwrap(root.attribute(forName: "style")?.stringValue)
    XCTAssertTrue(
      styleValue.utf8.contains(fontFamily.utf8),
      "style 属性値に元の fontFamily 文字列がそのまま保持される")

    let spans = try root.nodes(forXPath: ".//span")
    XCTAssertEqual(spans.count, 1)
    XCTAssertEqual(try root.nodes(forXPath: ".//*[not(self::div or self::span)]").count, 0)
    let spanText = try XCTUnwrap(spans.first?.stringValue)
    XCTAssertEqual(Data(spanText.utf8), Data(body.utf8), "結合文字付き記号が生タグにならず元の文字列を保つ")

    let spanOpen = "<span style=\"color: #ce9178;\">"
    let spanClose = "</span>"
    let openRange = try XCTUnwrap(html.range(of: spanOpen, options: .literal))
    let closeRange = try XCTUnwrap(
      html.range(of: spanClose, options: .literal, range: openRange.upperBound..<html.endIndex))
    let rawSpanBody = String(html[openRange.upperBound..<closeRange.lowerBound])
    XCTAssertFalse(rawSpanBody.utf8.contains(UInt8(ascii: "<")))
    XCTAssertFalse(rawSpanBody.utf8.contains(UInt8(ascii: ">")))
    XCTAssertFalse(rawSpanBody.utf8.contains(UInt8(ascii: "\"")))
    XCTAssertFalse(rawSpanBody.utf8.contains(UInt8(ascii: "'")))
    XCTAssertTrue(rawSpanBody.range(of: "&gt;\u{0308}", options: .literal) != nil)
    XCTAssertTrue(rawSpanBody.range(of: "&amp;\u{0301}lt;", options: .literal) != nil)
    XCTAssertTrue(rawSpanBody.range(of: "&quot;\u{0301}", options: .literal) != nil)
    XCTAssertTrue(rawSpanBody.range(of: "&#39;\u{FE0F}", options: .literal) != nil)
  }
}
