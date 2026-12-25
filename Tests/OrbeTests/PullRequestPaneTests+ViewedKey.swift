import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestPaneTests {
  func testVInTheListActsOnTheSelectedFile() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "前提: 列に焦点")
    openDiff("src/a.swift", hosted)
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    let shown = try XCTUnwrap(hosted.pane.diff).id.path
    let selected = shown == "b.swift" ? "src/a.swift" : "b.swift"
    hosted.pane.pullRequest.select(.file(selected))
    XCTAssertEqual(hosted.pane.diff?.id.path, shown, "前提: 選んだだけでは本体は替わらない")

    XCTAssertTrue(hosted.pane.handleViewedKey(.key("v", [])))
    XCTAssertEqual(hosted.pane.diff?.id.path, selected, "選んでいるファイルを先に開く")
    XCTAssertTrue(state.isViewed(selected))
    XCTAssertFalse(state.isViewed(shown))
    XCTAssertTrue(hosted.window.firstResponder === hosted.list, "焦点は列のまま")

    _ = try openReview(hosted)
    XCTAssertFalse(hosted.pane.handleViewedKey(.key("v", [])), "欄では字として入る")
    XCTAssertTrue(state.isViewed(selected))
  }

  func testVWhileThePaneHoldsTheFocusForTheListDoesNothing() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    openDiff("src/a.swift", hosted)
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    let shown = try XCTUnwrap(hosted.pane.diff).id.path
    hosted.pane.switchScreen(.files)
    hosted.pane.switchScreen(.pullRequest)
    XCTAssertEqual(hosted.pane.heldListFocus, .pullRequest, "前提: 面が焦点を預かる")
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane, "前提: 焦点は面自身")
    XCTAssertEqual(hosted.pane.diff?.id.path, shown, "前提: 本体は同じ diff")

    _ = hosted.pane.handleViewedKey(.key("v", []))
    XCTAssertFalse(state.isViewed(shown), "本体の diff の確認済みは変わらない")
  }
}
