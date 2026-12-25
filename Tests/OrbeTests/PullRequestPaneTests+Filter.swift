import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestPaneTests {
  func testTheFileShownInTheBodyStaysInTheFilteredListUntilTheBodyMovesOn() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let panel = hosted.pane.pullRequest
    openDiff("b.swift", hosted)
    panel.toggleUnviewedOnly()

    panel.toggleViewed("b.swift")
    panel.toggleViewed("src/a.swift")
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

  func filterField(_ hosted: Hosted) throws -> NSView {
    func fields(in view: NSView) -> [NSView] {
      (view is EditorTextField.Field ? [view] : []) + view.subviews.flatMap(fields(in:))
    }
    let found = fields(in: hosted.pane.sideHost)
    XCTAssertEqual(found.count, 1, "前提: 左の列の入力欄は絞り込みの欄だけ")
    return try XCTUnwrap(found.first)
  }
}
