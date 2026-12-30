import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private func initialDiff(old: String, new: String, width: CGFloat) throws -> (
    EditorDiff, MetalTextSurface
  ) {
    try repo.write("a.txt", old)
    XCTAssertTrue(repo.git(["commit", "-qam", "差分の基準となる本文を設定する"]).isSuccess)
    let (diff, surface) = try commentedDiff(Remote(), width: width) {
      try self.repo.write("a.txt", new)
    }
    pumpMain(until: { diff.placement == .placed }, "個別の差分の初回配置が完了する")
    surface.flush()
    return (diff, surface)
  }

  func testSwitchingTheFirstReplacementToInlineKeepsTheFirstDeletionAtTheTop() throws {
    let (diff, surface) = try initialDiff(
      old: String(repeating: "AAAA\n", count: 40), new: String(repeating: "BBBB\n", count: 40),
      width: Self.sideWidth)
    XCTAssertEqual(diff.presented, .side)
    XCTAssertEqual(surface.rows.y(ofLine: 0), 0)
    XCTAssertEqual(surface.scrollPosition.y, 0)

    resize(try XCTUnwrap(surface.placed.view.window), width: 900)
    pumpMain(until: { diff.presented == .inline }, "インライン表示に切り替わる")
    surface.flush()
    XCTAssertEqual(removedLines(surface.rows), Array(0..<40))
    XCTAssertEqual(surface.scrollPosition.y, 0)
    XCTAssertEqual(surface.viewport.top, RowPosition(line: 0, offset: -40))
  }

  func testWrappingTheInitialContextKeepsItsLastSegmentAndTheChangeInPlace() throws {
    let context = String(repeating: "word ", count: 18)
    let (_, surface) = try initialDiff(
      old: "\(context)\nold\n", new: "\(context)\nnew\n", width: 1180)
    XCTAssertEqual(surface.rows.segments(ofLine: 0), 1)
    let top = surface.rows.y(ofLine: 0) - surface.scrollPosition.y
    let change = surface.rows.y(ofLine: 1) - surface.scrollPosition.y

    resize(try XCTUnwrap(surface.placed.view.window), width: 700)
    surface.flush()
    let last = surface.rows.segments(ofLine: 0) - 1
    XCTAssertGreaterThan(last, 0)
    XCTAssertEqual(
      surface.rows.y(ofSegment: last, line: 0) - surface.scrollPosition.y, top, accuracy: 0.001)
    XCTAssertEqual(surface.rows.y(ofLine: 1) - surface.scrollPosition.y, change, accuracy: 0.001)
  }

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

  private func initialLineShiftsAfterReplies(on line: Int) throws -> (
    context: Double, change: Double
  ) {
    let remote = Remote()
    remote.threads = [earlierThread(line: line, comments: 1)]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    pumpMain(
      until: { diff.placement == .placed && layer.zone(thread: "earlier")?.isTypesetting == false },
      "最初の変更区間を表示し、先行スレッドの組版が完了する")
    surface.flush()
    let context = surface.rows.y(ofLine: 1) - surface.scrollPosition.y
    let change = surface.rows.y(ofLine: 2) - surface.scrollPosition.y
    try reloadEarlierThread(remote, in: layer, count: 4)
    surface.flush()
    return (
      surface.rows.y(ofLine: 1) - surface.scrollPosition.y - context,
      surface.rows.y(ofLine: 2) - surface.scrollPosition.y - change
    )
  }

  func testRepliesAboveTheInitialContextKeepBothContextAndFirstChangeInPlace() throws {
    let shifts = try initialLineShiftsAfterReplies(on: 1)
    XCTAssertEqual(shifts.context, 0, accuracy: 0.001)
    XCTAssertEqual(shifts.change, 0, accuracy: 0.001)
  }

  func testRepliesOnTheInitialContextKeepItInPlaceAndMoveTheFirstChangeDown() throws {
    let shifts = try initialLineShiftsAfterReplies(on: 2)
    XCTAssertEqual(shifts.context, 0, accuracy: 0.001)
    XCTAssertGreaterThan(shifts.change, 0)
  }

  private struct CommentPosition {
    let offset: CGFloat
    let top: Double
    let bottom: Double
    let viewportHeight: Double
  }

  private func widenThread(earlier: String, last: String) throws -> (
    before: CommentPosition, after: CommentPosition
  ) {
    let remote = Remote()
    remote.threads = [
      GitHubPullRequestReview.Thread(
        id: "target", path: "a.txt", lines: .at(.new, 100), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false,
        comments: (1...16).map {
          .init(
            id: "C\($0)", author: "you", body: $0 == 16 ? last : earlier,
            createdAt: Date(timeIntervalSince1970: Double($0)), isPending: $0 == 16)
        })
    ]
    let opened = try longCommentedTab(remote)
    let pane = opened.tab.faces.view.editor
    let window = try XCTUnwrap(pane.window)
    let pending = try XCTUnwrap(pane.pullRequest.state?.pendingComments.first)
    pane.reviewPopup.onOpenURL = { XCTFail("スレッドの移動先がブラウザです。\($0)") }
    pane.showOverview()
    let diff = try overviewDiff("a.txt", in: pane)
    let stack = try XCTUnwrap(pane.diffList?.stack as? MetalSurfaceStack)
    pumpMain(until: { diff.placement == .placed }, "差分の初回配置が完了する")
    openAllFolds(diff)
    pane.reviewPopup.press(pending)
    pumpMain(
      until: {
        diff.comments?.zone(thread: "target")?.isTypesetting == false
          && !diff.hasPendingReveal && !stack.isGliding
      }, "末尾のコメントへの移動とスレッドの組版が完了する")
    let surface = try engine(diff.newSurface)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "target"))
    func position() throws -> CommentPosition {
      surface.flush()
      let block = try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(zone)))
      let top = surface.rows.top(ofBlock: block) - surface.scrollPosition.y
      let span = try XCTUnwrap(zone.commentSpans[pending.id])
      let height = Double(surface.viewportLines.visible) * surface.rows.lineHeight
      XCTAssertLessThan(top, 0)
      return CommentPosition(
        offset: span.lowerBound, top: top + Double(span.lowerBound),
        bottom: top + Double(span.upperBound), viewportHeight: height)
    }
    let before = try position()
    let height = zone.pictureHeight
    resize(window, width: 1180)
    pumpMain(
      until: { !zone.isTypesetting && zone.pictureHeight < height },
      "幅の拡大による再組版でスレッドが縮む")
    XCTAssertGreaterThan(height - zone.pictureHeight, stack.size.height)
    return (before, try position())
  }

  func testWideningTheWindowKeepsTheLastRevealedCommentOfALongThreadVisible() throws {
    let body = String(repeating: "先行するコメントの本文です。", count: 24)
    let (before, after) = try widenThread(earlier: body, last: "末尾のコメント")
    XCTAssertLessThan(after.offset, before.offset)
    for position in [before, after] {
      XCTAssertGreaterThanOrEqual(position.top, -0.5)
      XCTAssertLessThanOrEqual(position.bottom, position.viewportHeight + 0.5)
    }
  }

  func testWideningTheWindowKeepsTheStartOfATallLastCommentAtTheTop() throws {
    let body = String(repeating: "末尾のコメントの本文です。", count: 260)
    let (before, after) = try widenThread(earlier: "先行するコメント", last: body)
    XCTAssertEqual(after.offset, before.offset)
    XCTAssertGreaterThan(before.bottom - after.bottom, before.viewportHeight)
    for position in [before, after] {
      XCTAssertEqual(position.top, 0, accuracy: 0.5)
      XCTAssertGreaterThan(position.bottom, position.viewportHeight)
    }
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
    let pane = opened.tab.faces.view.editor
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
