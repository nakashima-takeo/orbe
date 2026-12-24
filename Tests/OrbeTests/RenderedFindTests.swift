import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 整形表示のファイル内検索——見えている字だけを数え、読んでいる所から探し、次と前で回り、見えていない一致を画面に入れる。
///
/// 壊れると何が起きるか。見えている語が「一致なし」になる。件数に見えない一致が混ざり、Enter を押しても何も動かない。途中まで
/// 読んで探すと先頭へ飛ばされる。選んだ字で探せない。
@MainActor
final class RenderedFindTests: OrbeTestCase {
  /// 欄 `field` に検索語 `needle` を打つ。
  private func type(_ needle: String, into field: SearchBarModel) {
    field.needle = needle
    field.onNeedleChange?(needle)
  }

  /// 欄 `field` の件数が、`total` 件のうちの `selected` 件目になるまで待つ。
  private func wait(
    _ field: SearchBarModel, for selected: Int?, of total: Int, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { field.matchSelected == selected && field.matchTotal == total },
      "\(message): \(String(describing: field.matchSelected)) / \(String(describing: field.matchTotal))",
      file: file, line: line)
  }

  /// 整形表示の `index` 番目の文字列 `word` を、人の選択と同じく字の上で選び、届くまで待つ。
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

  /// 読めない画像の代わりに出た字も、見えている字として数える。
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

  /// 現在の一致は、最後に次・前で移った一致か、選んで ⌘F を押した一致。折りたたみを開いて数え直しても、ほかの一致へ移らない。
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

  // MARK: - 読んでいる所と検索

  /// `needle` を 3 つの段落と、整形表示では見えないリンクの行き先に置いた文書。最初の一致を先頭の近くに置くのは、画面の外の
  /// 一致へのスクロールの通知が、続く `scroll(to:)` の待ちに混ざらないようにするため。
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

  /// 欄を出したまま見せ方を替えると、欄は残り、替わった先の一致を数え直す。画面は動かない。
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

  /// 選んだ字は、⌘⇧F と ⌘F の検索語になる。空白は全角・半角・改行を区別しないので、元の本文で行が分かれている同じ字も見つかる。
  /// ⌘⇧F を先に見るのは、⌘F で焦点が欄へ移ると、検索語の出どころが欄に替わるため。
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
