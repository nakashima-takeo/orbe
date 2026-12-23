import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 整形表示のファイル内検索——見えている字だけを数え、次と前で回り、見えていない一致を画面に入れる。
///
/// 壊れると何が起きるか。見えている語が「一致なし」になる。件数に見えない一致が混ざり、Enter を押しても何も動かない。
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
}
