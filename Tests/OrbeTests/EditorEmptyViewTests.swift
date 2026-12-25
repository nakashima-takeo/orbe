import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class EditorEmptyViewTests: OrbeTestCase {
  func testAPullRequestWithoutChangedFilesShowsTheOverview() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(.noFiles, queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    let pane = scene.pane
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    pumpMain(until: { scene.isReady }, "PR の中身が揃う")
    pane.layoutSubtreeIfNeeded()
    let state = try XCTUnwrap(scene.panel.state)
    XCTAssertEqual(pane.shownDiffList, .pullRequestOverview(state), "本体は概要の一覧")
    let list = try XCTUnwrap(pane.diffList)
    let overview = try XCTUnwrap(list.lead as? PrOverviewZone, "先頭に概要の絵の区画がある")
    XCTAssertTrue(list.files.isEmpty, "変更ファイル 0 の一覧")
    XCTAssertTrue(list.stack.view.superview === pane.belowBar, "面の並びが本体へ載っている")
    XCTAssertFalse(pane.bodyRect.isEmpty, "本体の矩形が空でない")
    XCTAssertEqual(list.stack.view.frame, pane.bodyRect, "面の並びが本体の矩形へ置かれる")
    pumpMain(until: { !list.stack.visibleSections.isEmpty }, "先頭の概要区画が見えている")
    XCTAssertGreaterThan(
      overview.picture(width: pane.bodyRect.width).height, 0, "概要の絵が正の高さで組まれる")
    XCTAssertTrue(pane.faceHost.isHidden, "文字だけの器は出さない")
    XCTAssertTrue(pane.pullRequestNoticeHost.isHidden, "案内の器は隠す")
  }
}
