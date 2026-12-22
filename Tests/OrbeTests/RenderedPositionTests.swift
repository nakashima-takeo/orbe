import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 読んでいた所——見せ方を替えても、本文が変わっても、上端に見えていた字が上端に留まる。
///
/// 壊れると何が起きるか。直す所を見つけてコード表示へ替えると、別の所が出て探し直すことになる。エージェントが書き足すたびに、
/// 読んでいる行が画面の外へ流れる。
@MainActor
final class RenderedPositionTests: OrbeTestCase {
  /// 折り返しの差として許す行の数。
  private static let tolerance = 2.0
  /// 長い段落の途中・リスト・コードブロック・表・後ろの長い段落の中の語。
  private static let words = ["語0140", "語0312", "語0425", "語0520", "語0700"]

  /// 番号の付いた語を、折り返す長い段落・リスト・コードブロック・表に並べた文書。設定欄と絵文字を含み、改行は CRLF。
  private static func document() -> String {
    func words(_ range: ClosedRange<Int>, _ separator: String = " ") -> String {
      range.map { String(format: "語%04d", $0) + ($0 % 7 == 0 ? "😀" : "") }
        .joined(separator: separator)
    }
    let rows = (500...540).map { String(format: "| 語%04d | 値 |", $0) }
    return """
      ---
      title: 設定
      ---

      # 見出し

      \(words(1...280))

      - \(words(300...330, "\n- "))

      ```swift
      \(words(400...450, "\n"))
      ```

      | 列 | 値 |
      |---|---|
      \(rows.joined(separator: "\n"))

      \(words(600...1000))

      """.replacingOccurrences(of: "\n", with: "\r\n")
  }

  func testTheWordBeingReadInCodeComesToTheTopOfTheRenderedForm() throws {
    let hosted = try hostRendered()
    let document = try hosted.show(try caseFile("a.md", Self.document()))
    let surface = try engine(document)
    let lineHeight = try hosted.view.lineHeight()
    for word in Self.words {
      hosted.setForm(.code)
      surface.scroll(to: word, in: document.text)
      XCTAssertEqual(surface.rowsBelowTop(of: word, in: document.text), 0, "前提: \(word) を読む")
      hosted.setForm(.rendered)
      let top = try XCTUnwrap(hosted.view.top(of: word), word)
      XCTAssertEqual(top / lineHeight, 0, accuracy: Self.tolerance, word)
    }
  }

  func testTheWordBeingReadInTheRenderedFormComesToTheTopOfTheCode() throws {
    let hosted = try hostRendered()
    let document = try hosted.show(try caseFile("a.md", Self.document()))
    let surface = try engine(document)
    for word in Self.words {
      hosted.setForm(.rendered)
      try hosted.scroll(to: word)
      hosted.setForm(.code)
      let rows = try XCTUnwrap(surface.rowsBelowTop(of: word, in: document.text), word)
      XCTAssertEqual(rows, 0, accuracy: Self.tolerance, word)
    }
  }

  /// 読んでいる所より前に書き足されても、読んでいる語と、開いた折りたたみは動かない。
  func testAnEditAboveKeepsTheWordBeingReadAndTheOpenedDetails() throws {
    let details = "<details><summary>折りたたみ</summary>\n\n中の字\n\n</details>\n\n"
    let paragraphs = (1...60).map { String(format: "語%04d\n", $0) }.joined(separator: "\n")
    let hosted = try hostRendered()
    let view = hosted.view
    let document = try hosted.show(try caseFile("a.md", "# 見出し\n\n\(details)\(paragraphs)"))
    try view.run("document.querySelector('summary').click()")
    try view.wait(until: "return document.body.innerText.includes('中の字')", "折りたたみが開く")
    try hosted.scroll(to: "語0030")
    let before = try XCTUnwrap(view.top(of: "語0030"))

    document.surface.selectedRange = NSRange(location: 0, length: 0)
    document.surface.placeView.perform(
      #selector(NSResponder.insertText(_:)), with: "足した段落\n\n足した段落\n\n足した段落\n\n")
    try view.wait(until: "return document.body.innerText.includes('足した段落')", "書き足した字が出る")
    XCTAssertEqual(
      try XCTUnwrap(view.top(of: "語0030")), before, accuracy: try view.lineHeight() / 2)
    XCTAssertTrue(try view.text().contains("中の字"), "開いた折りたたみは開いたまま")
  }
}
