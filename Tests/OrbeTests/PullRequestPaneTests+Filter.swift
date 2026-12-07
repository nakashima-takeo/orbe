import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR のパネルの絞り込みと、面の本体（左の列の右）の結線——本体に diff を出しているファイルの行は、絞り込みの条件に
/// 合わなくても左の列に残り、本体が概要へ移ると消える。
///
/// 壊れると何が起きるか: 「未確認だけ」の間に、本体で見ているファイルを v で確認済みにすると、その行が左の列から消えて
/// 選択が隣の行へ移り、続けて押した v やチェックが別のファイルに当たる。
extension PullRequestPaneTests {
  func testTheFileShownInTheBodyStaysInTheFilteredListUntilTheBodyMovesOn() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let panel = hosted.pane.pullRequest
    openDiff("b.swift", hosted)
    panel.toggleUnviewedOnly()

    panel.toggleViewed("b.swift")
    panel.toggleViewed("src/a.swift")
    // 2 つの確認済みへの変更は同じ経路で列に反映されるので、後の src/a.swift が消えた時点で、b.swift の分も
    // 反映されている。
    pumpMain(
      until: { panel.layout.index[.file("src/a.swift")] == nil },
      "前提: 本体に出していないファイルは、確認済みにすると消える")
    XCTAssertNotNil(panel.layout.index[.file("b.swift")], "本体に出しているファイルは残る")

    let state = try XCTUnwrap(panel.state)
    panel.select(.overview)
    panel.openSelection(.browse)
    pumpMain(
      until: {
        hosted.pane.shownDiffList == .pullRequestOverview(state)
          && panel.layout.index[.file("b.swift")] == nil
      }, "本体が概要の一覧へ移ると消える")
  }

  /// PR のパネルの絞り込みの欄（PR の画面の左の列の、ただ 1 つの入力欄）。
  func filterField(_ hosted: Hosted) throws -> NSView {
    func fields(in view: NSView) -> [NSView] {
      (view is EditorTextField.Field ? [view] : []) + view.subviews.flatMap(fields(in:))
    }
    let found = fields(in: hosted.pane.sideHost)
    XCTAssertEqual(found.count, 1, "前提: 左の列の入力欄は絞り込みの欄だけ")
    return try XCTUnwrap(found.first)
  }
}
