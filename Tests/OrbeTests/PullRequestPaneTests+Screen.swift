import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestPaneTests {
  func testThePullRequestScreenShowsTheOverviewOfTheCurrentPullRequest() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let panel = hosted.pane.pullRequest
    let first = try XCTUnwrap(panel.state)
    XCTAssertEqual(hosted.pane.shownDiffList, .pullRequestOverview(first), "本体は概要の一覧")
    XCTAssertNil(hosted.pane.diff, "個別の差分は開かない")
    XCTAssertEqual(panel.selection, .overview)
    XCTAssertTrue(hosted.pane.pullRequestNoticeHost.isHidden)

    openDiff("b.swift", hosted)
    XCTAssertNil(hosted.pane.shownDiffList, "個別の間は一覧でない")
    XCTAssertTrue(hosted.pane.pullRequestNoticeHost.isHidden)
    panel.select(.overview)
    panel.openSelection(.browse)
    XCTAssertEqual(
      hosted.pane.shownDiffList, .pullRequestOverview(first), "「概要」の行で概要の一覧へ戻る")

    openDiff("b.swift", hosted)
    gitHub.number = 10
    panel.refresh()
    pumpMain(
      until: {
        guard let next = panel.state, next !== first else { return false }
        return hosted.pane.shownDiffList == .pullRequestOverview(next)
      }, "次の PR の概要の一覧に替わる")
    XCTAssertNil(hosted.pane.diff)
  }

  func testTheLocationOnThePullRequestScreenIsTheCurrentPullRequestAndTheRoot() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    var redraws = 0
    hosted.tab.group.onLocationChange = { redraws += 1 }
    hosted.tab.group.editor.selectScreen(.pullRequest)
    XCTAssertEqual(hosted.tab.group.editorLocation, .root(root), "PR が分かるまでは根だけ")
    pumpMain(
      until: { hosted.tab.group.editorLocation == .pullRequest(number: 9, root: root) }, "今の PR と根")

    redraws = 0
    gitHub.number = 10
    hosted.pane.pullRequest.refresh()
    pumpMain(
      until: { hosted.tab.group.editorLocation == .pullRequest(number: 10, root: root) },
      "次の PR の番号")
    XCTAssertGreaterThan(redraws, 0, "上位へ描き直しを求める")
  }

  func testSwitchingToNoPullRequestOrFailureClosesHeldListAndSingleAndShowsNotice() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let panel = hosted.pane.pullRequest
    let first = try XCTUnwrap(panel.state)
    openDiff("b.swift", hosted)
    let session = hosted.tab.group.editor
    XCTAssertNotNil(session.heldDiffList(on: .pullRequest), "前提: 概要の一覧を保持している")
    XCTAssertNotNil(hosted.pane.diff, "前提: 個別の差分を開いている")

    gitHub.holdsLookups = true
    gitHub.open = false
    panel.refresh()
    XCTAssertEqual(hosted.pane.diff?.id.path, "b.swift", "答えが出るまでは前の PR の表示を残す")
    XCTAssertNotNil(session.heldDiffList(on: .pullRequest))

    gitHub.holdsLookups = false
    gitHub.release()
    pumpMain(
      until: { hosted.pane.diff == nil && session.heldDiffList(on: .pullRequest) == nil },
      "PR なしが確定したら保持一覧と個別の両方を手放す")
    XCTAssertFalse(hosted.pane.pullRequestNoticeHost.isHidden, "PR なしの案内が出る")

    gitHub.open = true
    gitHub.files = []
    gitHub.number = 11
    panel.refresh()
    pumpMain(
      until: {
        guard let next = panel.state, next !== first else { return false }
        return hosted.pane.shownDiffList == .pullRequestOverview(next)
          && hosted.pane.diffList?.files.isEmpty == true
      }, "前提: 変更ファイル 0 件の PR で概要の一覧が出る")

    gitHub.number = 12
    gitHub.contentFails = true
    panel.refresh()
    pumpMain(
      until: {
        session.heldDiffList(on: .pullRequest) == nil && !hosted.pane.pullRequestNoticeHost.isHidden
      },
      "変更ファイル 0 件の PR から読み込み失敗の PR へ替わると一覧を手放して案内を出す")
  }

  func openDiff(_ path: String, _ hosted: Hosted) {
    hosted.pane.pullRequest.select(.file(path))
    hosted.pane.pullRequest.openSelection(.browse)
    pumpMain(until: { hosted.pane.diff?.id.path == path }, "前提: 本体に \(path) の diff")
  }
}
