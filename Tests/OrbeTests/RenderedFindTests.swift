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
    func waits(_ selected: Int, of total: Int, _ message: String) {
      pumpMain(
        until: { field.matchSelected == selected && field.matchTotal == total },
        "\(message): \(String(describing: field.matchSelected)) / \(String(describing: field.matchTotal))"
      )
    }

    type("needle", into: field)
    waits(1, of: 3, "大文字小文字を区別せず、装飾をまたぐ字を続いた字として数える")
    field.onNext?()
    waits(2, of: 3, "次の一致")
    field.onNext?()
    waits(3, of: 3, "次の一致")
    try view.wait(
      until: """
        const rect = [...document.querySelectorAll("p")].at(-1).getBoundingClientRect();
        return rect.top >= 0 && rect.bottom <= innerHeight;
        """, "見えていない一致は画面に入る")
    field.onNext?()
    waits(1, of: 3, "末尾の次は先頭")
    field.onPrev?()
    waits(3, of: 3, "先頭の前は末尾")

    try view.run("document.querySelector('summary').click()")
    waits(4, of: 4, "開いた折りたたみの中は数える")
  }

  // MARK: - 読んでいる所と検索

  /// `needle` を 3 つの段落と、整形表示では見えないリンクの行き先に置いた文書。最初の一致を先頭の近くに置くのは、画面の外の
  /// 一致へのスクロールの知らせが、続く `scroll(to:)` の待ちに混ざらないようにするため。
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
    pumpMain(
      until: { field.matchSelected == 2 && field.matchTotal == 3 },
      "画面の上端以降の最初の一致: \(String(describing: field.matchSelected))")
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
    pumpMain(until: { field.matchTotal == 4 }, "コード表示では、リンクの行き先も数える")
    XCTAssertTrue(pane.findField.model === field, "欄は残る")
    let rows = try XCTUnwrap(
      try engine(document).rowsBelowTop(of: "語0050", in: document.text))
    XCTAssertEqual(rows, 0, accuracy: 2, "コード表示へ替えても画面は動かない")

    pane.shell.setForm(.rendered)
    XCTAssertEqual(field.matchTotal, 4, "数え直すまでは前の件数のまま（「一致なし」を出さない）")
    hosted.waitShown()
    pumpMain(until: { field.matchTotal == 3 }, "整形表示の件数に戻る")
    let top = try XCTUnwrap(try view.top(of: "語0050"))
    XCTAssertEqual(top / (try view.lineHeight()), 0, accuracy: 2, "整形表示へ戻しても画面は動かない")
  }

  /// 選んだ字は、⌘⇧F と ⌘F の検索語になる。⌘⇧F を先に見るのは、⌘F で焦点が欄へ移ると、検索語の出どころが欄に替わるため。
  func testTheSelectedTextBecomesTheNeedle() throws {
    let hosted = try hostRendered()
    let (pane, view) = (hosted.pane, hosted.view)
    try hosted.show(try caseFile("a.md", "前の **選ぶ字** の後ろ\n"))
    XCTAssertTrue(hosted.window.makeFirstResponder(view.responder))

    try view.run("getSelection().selectAllChildren(document.querySelector('strong'))")
    pumpMain(until: { pane.projectSearchSeed() == "選ぶ字" }, "⌘⇧F の検索語になる")
    pane.showSearch()
    XCTAssertEqual(pane.findField.model?.needle, "選ぶ字", "⌘F の検索語になる")
  }
}
