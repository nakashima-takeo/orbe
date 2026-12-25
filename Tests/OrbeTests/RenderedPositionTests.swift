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

  /// 番号の付いた語を、折り返す長い段落・リスト・コードブロック・段落に空行なしで続く表に並べた文書。設定欄・絵文字・文書が
  /// 自分で書いた行の印を含み、改行は CRLF。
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

  /// 番号の付いた 1 行の段落だけの文書。
  private static let paragraphs = (1...60).map { String(format: "語%04d\n", $0) }
    .joined(separator: "\n")

  /// 文書の先頭に段落を足し、整形表示に出るまで待つ。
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

  /// 読んでいる所より前に書き足されても、読んでいる語と、開いた折りたたみは動かない。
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

  /// コード表示から替えた後に一度もスクロールしていなくても、読んでいる語は書き足されても動かず、コード表示へ戻しても上端に出る。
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

  /// 文書の先頭を見ていれば、先頭に書き足された字が見えるように、先頭のまま。少しでも読み進めていれば、同じ字を指す。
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

  /// 先頭へスクロールした知らせを、`change` が済むまで留めてから届ける。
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

  /// 差し替わる前の画面から遅れて届いた位置は、読んでいる所を動かさない。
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

  /// 開いた文書の見せる所へ移る前のスクロールが、移った後に遅れて届いても、次に本文が変わったときに前の所へ戻らない。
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

  /// 幅が変わって上の折り返しが増えても、読んでいる語は上端に留まる。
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

  // MARK: - 行の印が無い HTML

  /// 閉じた折りたたみを並べた文書。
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

  /// 閉じた折りたたみが並ぶ所を読んでいる間に、下の折りたたみを開いて上に書き足されても、読んでいる見出しは動かない。コード
  /// 表示では、その見出しが上端の近くに出る（HTML の中の位置は長さの割合で求めるので、数行ずれる）。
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
