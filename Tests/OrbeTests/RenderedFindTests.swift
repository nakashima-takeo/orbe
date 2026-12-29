import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class RenderedFindTests: OrbeTestCase {
  private func type(_ needle: String, into field: SearchBarModel) {
    field.needle = needle
    field.onNeedleChange?(needle)
  }

  private func wait(
    _ field: SearchBarModel, for selected: Int?, of total: Int, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { field.matchSelected == selected && field.matchTotal == total },
      "\(message): \(String(describing: field.matchSelected)) / \(String(describing: field.matchTotal))",
      file: file, line: line)
  }

  private func select(_ word: String, at index: Int = 0, in hosted: HostedRendered) throws {
    XCTAssertTrue(hosted.window.makeFirstResponder(hosted.view.responder))
    try hosted.view.run(
      """
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      let rest = index;
      while (walker.nextNode()) {
        const at = walker.currentNode.data.indexOf(word);
        if (at < 0 || rest-- > 0) continue;
        getSelection().setBaseAndExtent(
          walker.currentNode, at, walker.currentNode, at + word.length);
        return;
      }
      """, ["word": word, "index": index])
    pumpMain(until: { hosted.pane.rendered?.selectedText == word }, "選んだ字が届く")
  }

  func testFindCountsVisibleTextStepsAroundAndShowsTheMatch() throws {
    let filler = (1...60).map { "段落 \($0)\n" }.joined(separator: "\n")
    let hosted = try hostRendered()
    let (pane, view) = (hosted.pane, hosted.view)
    try hosted.show(
      try caseFile(
        "a.md",
        """
        # Needle 見出し

        **nee**dle と[別の字](https://example.com/needle)

        nee

        dle

        <details><summary>折りたたみ</summary>

        needle

        </details>

        \(filler)
        遠くの needle
        """))
    pane.showSearch()
    let field = try XCTUnwrap(pane.findField.model)

    type("needle", into: field)
    wait(field, for: 1, of: 3, "大文字小文字を区別せず、装飾をまたぐ字を続いた字として数える")
    field.onNext?()
    wait(field, for: 2, of: 3, "次の一致")
    field.onNext?()
    wait(field, for: 3, of: 3, "次の一致")
    try view.wait(
      until: """
        const rect = [...document.querySelectorAll("p")].at(-1).getBoundingClientRect();
        return rect.top >= 0 && rect.bottom <= innerHeight;
        """, "見えていない一致は画面に入る")
    field.onNext?()
    wait(field, for: 1, of: 3, "末尾の次は先頭")
    field.onPrev?()
    wait(field, for: 3, of: 3, "先頭の前は末尾")

    try view.run("document.querySelector('summary').click()")
    wait(field, for: 4, of: 4, "開いた折りたたみの中は数える")
  }

  func testFindCountsTheAlternativeTextOfAnUnreadableImage() throws {
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.md", "本文\n"))
    hosted.pane.showSearch()
    let field = try XCTUnwrap(hosted.pane.findField.model)
    type("needle", into: field)
    wait(field, for: nil, of: 0, "前提: 一致なし")
    try hosted.show(try caseFile("b.md", "![needle](none.png)\n"))
    wait(field, for: nil, of: 1, "画像の代わりに出た字を数える")
  }

  func testTheCurrentMatchIsTheOneLastSteppedToOrSelected() throws {
    let hosted = try hostRendered()
    let (pane, view) = (hosted.pane, hosted.view)
    try hosted.show(
      try caseFile(
        "a.md",
        """
        needle 一

        needle 二

        needle 三

        <details><summary>折りたたみ</summary>

        needle 四

        </details>
        """))
    try select("needle", in: hosted)
    pane.showSearch()
    let field = try XCTUnwrap(pane.findField.model)
    wait(field, for: 1, of: 3, "選んだ字の一致")
    field.onNext?()
    field.onNext?()
    wait(field, for: 3, of: 3, "2 つ先の一致")
    try view.run("document.querySelector('summary').click()")
    wait(field, for: 3, of: 4, "折りたたみを開いても、移った先の一致のまま")
    field.onPrev?()
    field.onPrev?()
    wait(field, for: 1, of: 4, "2 つ前の一致")
    try select("needle", at: 2, in: hosted)
    pane.showSearch()
    wait(field, for: 3, of: 4, "選び直した字の一致")
  }

  private static let scattered = (1...120).map { number -> String in
    let word = String(format: "語%04d", number)
    switch number {
    case 2, 60, 110: return "\(word) needle\n"
    case 3: return "\(word) [字](https://example.com/needle)\n"
    default: return "\(word)\n"
    }
  }.joined(separator: "\n")

  func testTypingSelectsTheFirstMatchBelowTheTopOfTheView() throws {
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.md", Self.scattered))
    try hosted.scroll(to: "語0050")
    hosted.pane.showSearch()
    let field = try XCTUnwrap(hosted.pane.findField.model)
    type("needle", into: field)
    wait(field, for: 2, of: 3, "画面の上端以降の最初の一致")
  }

  func testChangingTheFormKeepsTheFieldAndCountsAgainWithoutMoving() throws {
    let hosted = try hostRendered()
    let (pane, view) = (hosted.pane, hosted.view)
    let document = try hosted.show(try caseFile("a.md", Self.scattered))
    pane.showSearch()
    let field = try XCTUnwrap(pane.findField.model)
    type("needle", into: field)
    pumpMain(until: { field.matchTotal == 3 }, "前提: 整形表示で見えている一致")
    try hosted.scroll(to: "語0050")

    hosted.setForm(.code)
    XCTAssertEqual(field.matchTotal, 3, "数え直すまでは前の件数のまま（「一致なし」を出さない）")
    pumpMain(until: { field.matchTotal == 4 }, "コード表示では、リンクの行き先も数える")
    XCTAssertTrue(pane.findField.model === field, "欄は残る")
    let rows = try XCTUnwrap(
      try engine(document).rowsBelowTop(of: "語0050", in: document.text))
    XCTAssertEqual(rows, 0, accuracy: 2, "コード表示へ替えても画面は動かない")

    pane.shell.performFileAction(.show(.rendered))
    XCTAssertEqual(field.matchTotal, 4, "戻すときも、数え直すまでは前の件数のまま")
    hosted.waitShown()
    pumpMain(until: { field.matchTotal == 3 }, "整形表示の件数に戻る")
    let top = try XCTUnwrap(try view.top(of: "語0050"))
    XCTAssertEqual(top / (try view.lineHeight()), 0, accuracy: 2, "整形表示へ戻しても画面は動かない")
  }

  func testTheSelectedTextBecomesTheNeedle() throws {
    let hosted = try hostRendered()
    let pane = hosted.pane
    try hosted.show(try caseFile("a.md", "前の **図1\u{3000}概要** の後ろ\n\n図1\n概要\n"))

    try select("図1\u{3000}概要", in: hosted)
    XCTAssertEqual(pane.projectSearchSeed(), "図1\u{3000}概要", "⌘⇧F の検索語になる")
    pane.showSearch()
    let field = try XCTUnwrap(pane.findField.model)
    XCTAssertEqual(field.needle, "図1\u{3000}概要", "⌘F の検索語になる")
    wait(field, for: 1, of: 2, "選んだ字と、行の分かれた同じ字が見つかる")
  }
}
