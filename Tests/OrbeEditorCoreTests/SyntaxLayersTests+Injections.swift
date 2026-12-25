import Foundation
import XCTest

@testable import OrbeEditorCore

extension SyntaxLayersTests {
  func testACodeBlockDoesNotContinueIntoTheNextOne() throws {
    let source = "```js\nlet a = 1 /* open\n```\n\n# Heading\n\n```js\nlet b = 2 */ + 3\n```\n"
    let layers = try parsed(source, .markdown)
    XCTAssertNotEqual(role(of: "Heading", in: source, layers), .comment, "間の見出しはコメントではない")
    XCTAssertEqual(role(of: "let b", in: source, layers), .keyword, "2 つ目のコードブロックはコードとして始まる")
  }

  func testAnInlineBacktickDoesNotSpanParagraphs() throws {
    let source = "a `b\n\nc` d\n"
    let layers = try parsed(source, .markdown)
    XCTAssertEqual(role(of: "b", in: source, layers), nil)
    XCTAssertEqual(role(of: "c", in: source, layers), nil)
  }

  func testQuoteMarksAreOutsideTheInlineInjection() throws {
    let source = "> `a\n> b`\n"
    let layers = try parsed(source, .markdown)
    XCTAssertEqual(role(of: "a", in: source, layers), .string, "前提: 行をまたぐコードスパン")
    XCTAssertEqual(role(of: "b", in: source, layers), .string, "前提: 行をまたぐコードスパン")
    XCTAssertNotEqual(role(of: "> b", in: source, layers), .string, "続きの `>` は注入の外")
  }

  func testTaggedTemplatePiecesAreOneTree() throws {
    let source = "const a = css`a { color: ${c}; margin: 0 }`;\n"
    let layers = try parsed(source, .javascript)
    XCTAssertEqual(role(of: "color", in: source, layers), .variable, "前提: 宣言の塊の中の性質の名前")
    XCTAssertEqual(role(of: "margin", in: source, layers), .variable, "`${}` の後ろも同じ宣言の塊の続き")
  }

  func role(of needle: String, in source: String, _ layers: SyntaxLayers) -> SyntaxRole? {
    let at = (source as NSString).range(of: needle).location
    XCTAssertNotEqual(at, NSNotFound, "前提: 本文に \(needle) がある")
    return layers.roles(in: NSRange(location: 0, length: source.utf16.count))
      .first { NSLocationInRange(at, $0.range) }?.role
  }
}
