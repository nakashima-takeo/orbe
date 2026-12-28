import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private func earlierThread(line: Int, comments: Int) -> GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: "earlier", path: "a.txt", lines: .at(.new, line), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: (1...comments).map {
        .init(
          id: "earlier-\($0)", author: "you", body: "コメント \($0)",
          createdAt: Date(timeIntervalSince1970: Double($0)), isPending: false)
      })
  }

  private func reloadEarlierThread(_ remote: Remote, in layer: PrCommentLayer, count: Int) throws {
    let zone = try XCTUnwrap(layer.zone(thread: "earlier"))
    let line = try XCTUnwrap(remote.threads[0].lines?.end.line)
    let height = zone.pictureHeight
    remote.threads[0] = earlierThread(line: line, comments: count)
    layer.state.reload()
    pumpMain(
      until: {
        layer.isSettled && zone.commentSpans.count == count && !zone.isTypesetting
      }, "再読み込み後の返信の組版が完了する")
    XCTAssertNotEqual(zone.pictureHeight, height)
  }

  func testTheFirstChangeInASinglePullRequestDiffStaysInPlaceWhenRepliesArrive() throws {
    let remote = Remote()
    remote.threads = [earlierThread(line: 1, comments: 1)]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    pumpMain(
      until: { diff.placement == .placed && layer.zone(thread: "earlier")?.isTypesetting == false },
      "最初の変更行を表示し、先行スレッドの組版が完了する")
    surface.flush()
    let top = surface.rows.y(ofLine: 2) - surface.scrollPosition.y
    try reloadEarlierThread(remote, in: layer, count: 4)
    surface.flush()
    XCTAssertEqual(surface.rows.y(ofLine: 2) - surface.scrollPosition.y, top, accuracy: 0.001)
  }

  func testShowingAnOldSideThreadFromTheOverviewKeepsItsTopAcrossReloadsAndModeChanges() throws {
    let remote = Remote()
    remote.threads = [
      earlierThread(line: 150, comments: 1),
      GitHubPullRequestReview.Thread(
        id: "target", path: "a.txt", lines: .at(.old, 150), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: [
          .init(
            id: "target-1", author: "me", body: "対象のコメント",
            createdAt: Date(timeIntervalSince1970: 100), isPending: true)
        ]),
    ]
    let opened = try longCommentedTab(remote)
    let pane = opened.tab.group.view.editor
    let window = try XCTUnwrap(pane.window)
    pane.showOverview()
    let overview = try XCTUnwrap(pane.diffList?.lead as? PrOverviewZone)
    let stack = try XCTUnwrap(pane.diffList?.stack as? MetalSurfaceStack)
    overview.zone(.pressed(PrOverviewControl.show("target")))
    let diff = try overviewDiff("a.txt", in: pane)
    let layer = try XCTUnwrap(diff.comments)
    pumpMain(
      until: {
        diff.placement == .placed && layer.zone(thread: "target")?.isTypesetting == false
          && layer.zone(thread: "earlier")?.isTypesetting == false
          && !diff.hasPendingReveal && !stack.isGliding
      }, "概要から指定したスレッドに移動し、両方のスレッドの組版が完了する")
    let target = try XCTUnwrap(layer.zone(thread: "target"))
    let top = { () throws -> Double in
      let surface = try self.engine(target.surface)
      surface.flush()
      let block = try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(target)))
      return surface.rows.top(ofBlock: block) - surface.scrollPosition.y
    }
    let expected = try top()
    XCTAssertGreaterThanOrEqual(expected, 0)
    XCTAssertLessThan(expected, Double(stack.size.height))
    for (width, count) in [(Self.sideWidth, 4), (CGFloat(900), 2)] {
      resize(window, width: width)
      let side = width == Self.sideWidth
      pumpMain(
        until: {
          let surface = side ? diff.oldSurface : diff.newSurface
          return diff.presented == (side ? .side : .inline) && surface != nil
            && target.surface === surface && !target.isTypesetting
        }, "表示の切り替え後に古い側のスレッドを配置する")
      XCTAssertEqual(try top(), expected, accuracy: 0.001)
      try reloadEarlierThread(remote, in: layer, count: count)
      XCTAssertEqual(try top(), expected, accuracy: 0.001)
    }
  }
}
