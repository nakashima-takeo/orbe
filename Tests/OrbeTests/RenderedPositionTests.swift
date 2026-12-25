import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class RenderedPositionTests: OrbeTestCase {
  private static let tolerance = 2.0
  private static let words = ["語0140", "語0312", "語0425", "語0520", "語0700"]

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

      <p data-sourcepos="1:9223372036854777856-1:9223372036854777856">書かれた行の印</p>

      \(words(1...280))

      - \(words(300...330, "\n- "))

      ```swift
      \(words(400...450, "\n"))
      ```

      表の説明
      | 列 | 値 |
      |---|---|
      \(rows.joined(separator: "\n"))

      \(words(600...1400))

      """.replacingOccurrences(of: "\n", with: "\r\n")
  }

  private static let paragraphs = (1...60).map { String(format: "語%04d\n", $0) }
    .joined(separator: "\n")

  private func prependParagraphs(to document: EditorDocument, shownIn view: RenderedView) throws {
    let text = document.text.substring(NSRange(location: 0, length: document.text.length))
    document.surface.replaceAll(with: String(repeating: "足した段落\n\n", count: 3) + text)
    try view.waitVisible("足した段落")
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

  func testAnEditAboveKeepsTheWordBeingReadAndTheOpenedDetails() throws {
    let details = "<details><summary>折りたたみ</summary>\n\n中の字\n\n</details>\n\n"
    let hosted = try hostRendered()
    let view = hosted.view
    let document = try hosted.show(
      try caseFile("a.md", "# 見出し\n\n\(details)\(Self.paragraphs)"))
    try view.run("document.querySelector('summary').click()")
    try view.waitVisible("中の字")
    try hosted.scroll(to: "語0030")
    let before = try XCTUnwrap(view.top(of: "語0030"))

    try prependParagraphs(to: document, shownIn: view)
    XCTAssertEqual(
      try XCTUnwrap(view.top(of: "語0030")), before, accuracy: try view.lineHeight() / 2)
    try view.waitVisible("中の字")
  }

  func testAnEditAboveKeepsTheWordBroughtFromTheCode() throws {
    let hosted = try hostRendered()
    let view = hosted.view
    let document = try hosted.show(try caseFile("a.md", Self.paragraphs))
    let surface = try engine(document)
    hosted.setForm(.code)
    surface.scroll(to: "語0030", in: document.text)
    hosted.setForm(.rendered)
    let before = try XCTUnwrap(view.top(of: "語0030"))

    try prependParagraphs(to: document, shownIn: view)
    XCTAssertEqual(
      try XCTUnwrap(view.top(of: "語0030")), before, accuracy: try view.lineHeight() / 2)
    hosted.setForm(.code)
    let rows = try XCTUnwrap(surface.rowsBelowTop(of: "語0030", in: document.text))
    XCTAssertEqual(rows, 0, accuracy: Self.tolerance)
  }

  func testThePlaceStaysAtTheTopOnlyWhenTheTopIsShown() {
    let (old, new) = (TextRope("a\nb\n"), TextRope("x\na\nb\n"))
    func moved(shift: Double) -> DocumentStack.RenderedPlace {
      DocumentStack.RenderedPlace(position: ReadingPosition(offset: 0), shift: shift)
        .moved(from: old, to: new)
    }
    XCTAssertEqual(moved(shift: 0).position, ReadingPosition(offset: 0))
    XCTAssertEqual(moved(shift: 40).position, ReadingPosition(offset: 2))
    XCTAssertEqual(moved(shift: 40).shift, 40)
  }

  private func reportTheTopLate(
    in view: RenderedView, after change: () throws -> Void
  ) throws {
    try view.run(
      """
      const { send } = OrbeView;
      const held = new Promise((resolve) => {
        OrbeView.send = (kind, body) => {
          if (kind !== "place") return send(kind, body);
          OrbeView.send = send;
          resolve(() => send(kind, body));
        };
      });
      document.scrollingElement.scrollTop = 0;
      globalThis.reportLate = await held;
      """, in: RenderedPage.world)
    try change()
    try view.run("reportLate()", in: RenderedPage.world)
  }

  func testAPlaceReportedByTheReplacedContentIsIgnored() throws {
    let hosted = try hostRendered()
    let document = try hosted.show(try caseFile("a.md", Self.paragraphs))
    try hosted.scroll(to: "語0030")
    let stack = hosted.session.documentStack(of: document)
    var place = stack.place
    try reportTheTopLate(in: hosted.view) {
      try prependParagraphs(to: document, shownIn: hosted.view)
      place = stack.place
    }
    XCTAssertEqual(stack.place, place)
    try hosted.scroll(to: "語0040")
  }

  func testAPlaceReportedBeforeTheMoveToTheOpenedLineIsIgnored() throws {
    let hosted = try hostRendered()
    let view = hosted.view
    let document = try hosted.show(try caseFile("a.md", Self.paragraphs))
    try hosted.scroll(to: "語0010")
    let limit = Self.tolerance * (try view.lineHeight())
    try reportTheTopLate(in: view) {
      hosted.pane.revealOpened(document, at: .suggested(.line(59)))
      let isMoved = try waitUntil(10) { abs(try view.top(of: "語0030") ?? .infinity) <= limit }
      XCTAssertTrue(isMoved, "前提: 見せる所へ移る")
    }

    try prependParagraphs(to: document, shownIn: view)
    XCTAssertEqual(try XCTUnwrap(view.top(of: "語0030")), 0, accuracy: limit)
  }

  func testANarrowerWindowKeepsTheWordBeingRead() throws {
    let hosted = try hostRendered()
    let view = hosted.view
    try hosted.show(try caseFile("a.md", Self.document()))
    try hosted.scroll(to: "語0140")
    let width = try XCTUnwrap(view.run("return innerWidth") as? Double)

    hosted.window.setContentSize(NSSize(width: 600, height: 400))
    hosted.window.contentView?.layoutSubtreeIfNeeded()
    try view.wait(until: "return innerWidth < \(width)", "前提: 面が狭くなる")
    let limit = Self.tolerance * (try view.lineHeight())
    var top = Double.infinity
    let isKept = try waitUntil(10) {
      top = try XCTUnwrap(view.top(of: "語0140"))
      return abs(top) <= limit
    }
    XCTAssertTrue(isKept, "語0140 は上端から \(top) px")
  }

  private static let questions =
    "# 見出し\n\n"
    + (1...60).map { number in
      let answer = (1...12).map { "\n続き \($0)" }.joined()
      return String(
        format: "<details><summary>問%04d</summary>\n\n答%04d%@\n\n</details>\n", number, number,
        answer)
    }.joined(separator: "\n")

  func testADocumentOfHTMLAloneOpensAtTheTop() throws {
    let paragraphs = (1...60).map { String(format: "<p>語%04d</p>", $0) }
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.md", paragraphs.joined(separator: "\n\n") + "\n"))
    XCTAssertEqual(try hosted.view.run("return document.scrollingElement.scrollTop") as? Double, 0)
  }

  func testAQuestionAmongClosedDetailsStaysInPlace() throws {
    let hosted = try hostRendered()
    let view = hosted.view
    let document = try hosted.show(try caseFile("a.md", Self.questions))
    try hosted.scroll(to: "問0020")
    let before = try XCTUnwrap(view.top(of: "問0020"))

    try view.run("document.querySelectorAll('summary')[24].click()")
    try view.waitVisible("答0025")
    try prependParagraphs(to: document, shownIn: view)
    XCTAssertEqual(
      try XCTUnwrap(view.top(of: "問0020")), before, accuracy: try view.lineHeight() / 2)
    hosted.setForm(.code)
    let rows = try XCTUnwrap(
      try engine(document).rowsBelowTop(of: "問0020", in: document.text))
    XCTAssertTrue((0...5).contains(rows), "上端から \(rows) 行")
  }
}
