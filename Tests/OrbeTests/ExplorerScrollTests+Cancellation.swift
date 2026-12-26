import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ExplorerScrollTests {
  private func rebuildScrollViewBeforePendingApplies(
    _ hosted: Hosted, from previous: NSScrollView
  ) throws -> NSScrollView {
    hosted.pane.filesPanel = .search
    pumpMain(until: { self.explorerScrollView(in: hosted.pane) == nil }, "ツリーが外れる")
    hosted.pane.showExplorer()
    hosted.pane.sideHost.layoutSubtreeIfNeeded()
    let rebuilt = try XCTUnwrap(explorerScrollView(in: hosted.pane))
    XCTAssertNotIdentical(rebuilt, previous, "前提: 再表示で同期的に新しいスクロールビューが作られる")
    XCTAssertEqual(rebuilt.documentVisibleRect.minY, 0, "前提: 保留移動の適用前である")
    return rebuilt
  }

  private func makeLineWheelEvent(at windowPoint: NSPoint, deltaY: Int32 = -2) throws -> NSEvent {
    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1,
        wheel1: deltaY, wheel2: 0, wheel3: 0))
    let flip = NSScreen.screens.first?.frame.height ?? 0
    wheel.location = CGPoint(x: windowPoint.x, y: flip - windowPoint.y)
    return try XCTUnwrap(NSEvent(cgEvent: wheel))
  }

  func testUserScrollCancelsPendingRestoreWithoutPullingBack() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40, offscreen: true)
    scroll(initial, to: 300)

    let liveCancelled = try rebuildScrollViewBeforePendingApplies(hosted, from: initial)
    NotificationCenter.default.post(
      name: NSScrollView.willStartLiveScrollNotification, object: liveCancelled)
    nextTurn()
    flush(hosted.window)
    nextTurn()
    XCTAssertEqual(
      liveCancelled.documentVisibleRect.minY, 0,
      "ライブスクロール開始で保留復元が取り消され 300 へ引き戻されない")

    let afterLiveCancel = try hideAndShow(hosted, from: liveCancelled)
    pumpMain(
      until: {
        guard let document = afterLiveCancel.documentView else { return false }
        return document.frame.height > afterLiveCancel.documentVisibleRect.height * 2
      }, "ライブスクロール解除後の再表示でツリーが溢れる")
    flush(hosted.window)
    nextTurn()
    XCTAssertEqual(
      afterLiveCancel.documentVisibleRect.minY, 0,
      "ライブスクロール解除時の位置 0 が即時記録され、再表示でも古い 300 へ戻らない")

    scroll(afterLiveCancel, to: 300)
    let wheelCancelled = try rebuildScrollViewBeforePendingApplies(hosted, from: afterLiveCancel)
    var sawDidLiveScroll = false
    let token = NotificationCenter.default.addObserver(
      forName: NSScrollView.didLiveScrollNotification, object: wheelCancelled, queue: nil
    ) { _ in sawDidLiveScroll = true }
    defer { NotificationCenter.default.removeObserver(token) }

    let wheelPoint = wheelCancelled.convert(
      NSPoint(x: wheelCancelled.bounds.midX, y: wheelCancelled.bounds.midY), to: nil)
    hosted.window.sendEvent(try makeLineWheelEvent(at: wheelPoint))
    pumpMain(until: { wheelCancelled.documentVisibleRect.minY > 0 }, "ホイールでツリーが動く")
    let userY = wheelCancelled.documentVisibleRect.minY
    XCTAssertLessThan(userY, 150, "前提: ユーザー操作の位置は 300 より浅い")
    nextTurn()
    flush(hosted.window)
    nextTurn()
    XCTAssertTrue(
      sawDidLiveScroll, "ステップ式ホイールが対象 scrollView の didLiveScrollNotification を発火させる")
    XCTAssertEqual(
      wheelCancelled.documentVisibleRect.minY, userY, accuracy: 1,
      "ホイール操作後は古い保留復元 300 へ引き戻されない（操作しない場合の復元は SidebarScrollbarTests が担保する）")
  }

  func testNonUserBoundsChangeAndOtherWindowWheelDoNotCancelPendingRestore() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40, offscreen: true)
    scroll(initial, to: 300)

    let pending = try rebuildScrollViewBeforePendingApplies(hosted, from: initial)

    let otherWindow = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    holdUntilTestEnds(otherWindow)
    let otherScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 240))
    otherScroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 1000))
    otherWindow.contentView = otherScroll

    let otherEvent = try makeLineWheelEvent(at: NSPoint(x: 150, y: 120))
    NSApp.postEvent(otherEvent, atStart: true)
    let dequeued = try XCTUnwrap(
      NSApp.nextEvent(
        matching: .scrollWheel, until: .distantPast,
        inMode: RunLoop.Mode(rawValue: "OrbeTestDequeueOnly"), dequeue: true))
    otherWindow.sendEvent(dequeued)
    XCTAssertEqual(
      NSApp.currentEvent?.type, .scrollWheel,
      "前提: 他ウィンドウのホイールイベントが NSApp.currentEvent に残っている")
    XCTAssertEqual(
      pending.documentVisibleRect.minY, 0,
      "前提: 他ウィンドウへのホイール後もエクスプローラーの保留復元は未適用のまま")

    pending.contentView.scroll(to: NSPoint(x: 0, y: 12))
    pending.reflectScrolledClipView(pending.contentView)
    NotificationCenter.default.post(
      name: NSView.boundsDidChangeNotification, object: pending.contentView)

    pumpMain(
      until: { abs(pending.documentVisibleRect.minY - 300) <= 1 },
      "他ウィンドウのホイール残存中に非ユーザー起因の boundsDidChange が起きても保留復元が取り消されず 300 へ戻る")
  }
}
