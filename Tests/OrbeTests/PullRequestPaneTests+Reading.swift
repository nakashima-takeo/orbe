import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestPaneTests {
  func testAShownPaneTracksThePullRequestWithoutReadingItsContentUntilThePullRequestScreen() throws
  {
    let hosted = host(try registeredRoot())
    pumpMain(
      until: { hosted.pane.pullRequest.state?.key.id.number == self.gitHub.number },
      "Files の画面のままでも今の PR が分かる")
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    XCTAssertFalse(state.isWatched, "PR の画面を出すまで中身は読まない")

    hosted.pane.switchScreen(.pullRequest)
    XCTAssertTrue(state.isWatched, "PR の画面を出せば中身を読む")
  }

  func testSwitchingToThePullRequestWhileItIsReadFocusesTheListOnceItsRowsArrive() throws {
    func listGetsTheFocus(_ hosted: Hosted, _ message: String) {
      gitHub.release()
      pumpMain(until: { hosted.window.firstResponder === hosted.list }, message)
      guard let state = hosted.pane.pullRequest.state else {
        return XCTFail("\(message): PR の状態がある")
      }
      XCTAssertEqual(
        hosted.pane.shownDiffList, .pullRequestOverview(state), "\(message): 本体は概要の一覧")
    }

    gitHub.holdsLookups = true
    let first = host(try registeredRoot())
    pumpMain(until: { !self.gitHub.held.isEmpty }, "前提: 今の PR を問い合わせている")
    first.pane.switchScreen(.pullRequest)
    listGetsTheFocus(first, "今の PR の答えを待つ間に切り替えても、行が出たら列に焦点が入る")

    gitHub.holdsLookups = false
    gitHub.contentFails = true
    let again = host(try registeredRoot())
    pumpMain(until: { again.pane.pullRequest.state != nil }, "前提: 今の PR が分かる")
    let state = try XCTUnwrap(again.pane.pullRequest.state)
    again.pane.switchScreen(.pullRequest)
    pumpMain(until: { state.isWatched && !state.isReading }, "前提: 中身の読みが失敗で終わる")
    XCTAssertNil(state.content, "前提: 中身は無い")
    again.pane.switchScreen(.files)
    gitHub.contentFails = false
    gitHub.holdsContents = true
    again.pane.switchScreen(.pullRequest)
    pumpMain(until: { state.isReading }, "前提: 出し直すと読み直す")
    listGetsTheFocus(again, "失敗の後の出し直しでも、読めて行が出たら列に焦点が入る")
  }

  func testFindingNoPullRequestWhileWaitingKeepsALaterPullRequestFromTakingTheFocus() throws {
    gitHub.holdsLookups = true
    gitHub.open = false
    let hosted = host(try registeredRoot())
    pumpMain(until: { !self.gitHub.held.isEmpty }, "前提: 今の PR を問い合わせている")
    hosted.pane.switchScreen(.pullRequest)
    gitHub.release()
    pumpMain(
      until: {
        if case .noPullRequest = hosted.pane.pullRequest.pullRequest.answer { true } else { false }
      }, "前提: PR が無いと分かる")

    gitHub.holdsLookups = false
    gitHub.open = true
    hosted.pane.pullRequest.refresh()
    pumpMain(
      until: { hosted.list.window != nil && !hosted.pane.pullRequest.focusRequest },
      "前提: PR が現れて列が出る")
    XCTAssertFalse(hosted.window.firstResponder === hosted.list, "現れた PR の列は焦点を取らない")
  }
}
