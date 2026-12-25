import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension FramePerfTests {
  func testWrappedLongParagraphs() throws {
    _ = try measure(
      label: "wrapped-paragraphs", text: Self.paragraphs(length: 2_000, bytes: 200_000))
  }

  func testTypingInALongWrappedParagraph() throws {
    let opened = try attach(Self.paragraphs(length: 5_000, bytes: 200_000))
    let text = opened.document.text
    let row = text.lineCount / 2
    XCTAssertNotNil(opened.surface.rows.wrap(ofLine: row), "前提: 打つ行は折り返す")
    _ = gateStrokes(
      opened, scenario: "typing", label: "wrapped-paragraph",
      caret: text.lineStart(row) + text.contentRange(ofRow: row).length / 2, stroke: Self.type)
  }

  static func paragraphs(length: Int, bytes: Int) -> String {
    let phrases = [
      "テキスト面は、行ごとの折り返しを縦の並びに載せる。", "The wrap width is the text area minus one cell. ",
      "続きの段は、行頭の空白の幅だけ字下げする（`wrappingIndent`）。", "句読点と閉じ括弧は段の頭に来ない。",
      "`LineWrap.wrap(_:_:)` は字ごとの幅を足して段を分ける。", "1MB の文書でも、全部の行を同期で計算する。",
    ]
    var text = ""
    var row = 0
    while text.utf8.count < bytes {
      var line = "\(row). "
      var k = row
      while line.count < length {
        line += phrases[k % phrases.count]
        k = (k * 31 + 7) % 1_000_003
      }
      text += line + "\n\n"
      row += 1
    }
    return text
  }
}
