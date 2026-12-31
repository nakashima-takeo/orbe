import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ExplorerScrollTests {
  private func rebuildScrollViewBeforePendingApplies(
    _ hosted: Hosted, from previous: NSScrollView
  ) throws -> NSScrollView {
    hosted.pane.filesPanel = .search
    pumpMain(until: { hosted.pane.searchResults.window === hosted.window }, "検索結果の一覧の表示")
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

  func testOnlyVerticalThumbDragsAtTheTopCancelPendingRestore() throws {
    try checkThumbDrag(by: NSPoint(x: 0, y: 8), at: 0, afterRestore: 0)
    try checkThumbDrag(by: NSPoint(x: -8, y: 0), at: 0, afterRestore: 300)
  }

  func testHorizontalThumbDragAfterRestorationKeepsTheRestoredPosition() throws {
    try checkThumbDrag(by: NSPoint(x: -8, y: 0), at: 300, afterRestore: 300) { _ in
      nextTurn()
    }
  }

  func testHorizontalThumbDragAfterCorrectionKeepsThePendingRestore() throws {
    try checkThumbDrag(by: NSPoint(x: -8, y: 0), at: 12, afterRestore: 300) { pending in
      scroll(pending, to: 12)
    }
  }

  private func checkThumbDrag(
    by delta: NSPoint, at position: CGFloat, afterRestore expected: CGFloat,
    beforeDrag: (NSScrollView) -> Void = { _ in }
  ) throws {
    let (hosted, initial) = try hostExplorer()
    scroll(initial, to: 300)
    XCTAssertEqual(initial.documentVisibleRect.minY, 300)
    let pending = try rebuildScrollViewBeforePendingApplies(hosted, from: initial)
    let thumb = try XCTUnwrap(pending.subviews.compactMap { $0 as? SidebarScrollbar }.first)
    thumb.hover(true)
    let center = NSPoint(x: thumb.frame.midX, y: thumb.frame.midY)
    XCTAssertIdentical(thumb.hitTest(center), thumb)
    let start = thumb.centerInWindow
    let end = NSPoint(x: start.x + delta.x, y: start.y + delta.y)
    thumb.mouseDown(with: .mouse(.leftMouseDown, at: start, in: hosted.window))
    beforeDrag(pending)
    XCTAssertEqual(pending.documentVisibleRect.minY, position, "ドラッグ直前の表示位置")

    let onScroll = try XCTUnwrap(thumb.onScroll)
    var requests: [CGFloat] = []
    thumb.onScroll = { offset in
      requests.append(offset)
      onScroll(offset)
    }
    defer { thumb.onScroll = onScroll }
    thumb.mouseDragged(with: .mouse(.leftMouseDragged, at: end, in: hosted.window))
    XCTAssertEqual(requests, [], "水平移動と上端からの上向きの移動ではスクロール要求なし")
    XCTAssertEqual(pending.documentVisibleRect.minY, position, "ドラッグ直後の表示位置")
    thumb.mouseUp(with: .mouse(.leftMouseUp, at: end, in: hosted.window))

    nextTurn()
    XCTAssertEqual(pending.documentVisibleRect.minY, expected, "解放と復元処理後の表示位置")
    let rebuilt = try rebuildScrollViewBeforePendingApplies(hosted, from: pending)
    nextTurn()
    XCTAssertEqual(rebuilt.documentVisibleRect.minY, expected, "再表示後の位置")
  }

  func testUserScrollCancelsPendingRestoreWithoutPullingBack() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40, offscreen: true)
    var active = initial

    for notification in [
      NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification,
    ] {
      scroll(active, to: 300)
      let cancelled = try rebuildScrollViewBeforePendingApplies(hosted, from: active)
      NotificationCenter.default.post(name: notification, object: cancelled)
      nextTurn()
      flush(hosted.window)
      nextTurn()
      XCTAssertEqual(
        cancelled.documentVisibleRect.minY, 0,
        "\(notification.rawValue) で保留復元が取り消され 300 へ引き戻されない")

      let afterCancel = try hideAndShow(hosted, from: cancelled)
      pumpMain(
        until: {
          guard let document = afterCancel.documentView else { return false }
          return document.frame.height > afterCancel.documentVisibleRect.height * 2
        }, "ライブスクロール解除後の再表示でツリーが溢れる")
      flush(hosted.window)
      nextTurn()
      XCTAssertEqual(
        afterCancel.documentVisibleRect.minY, 0,
        "\(notification.rawValue) での解除時に位置 0 が即時記録され、再表示でも古い 300 へ戻らない")
      active = afterCancel
    }

    scroll(active, to: 300)
    let wheelCancelled = try rebuildScrollViewBeforePendingApplies(hosted, from: active)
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
    placeOffscreen(otherWindow)
    otherWindow.layoutIfNeeded()

    var sawOtherWillStartLiveScroll = false
    let otherToken = NotificationCenter.default.addObserver(
      forName: NSScrollView.willStartLiveScrollNotification, object: otherScroll, queue: nil
    ) { _ in sawOtherWillStartLiveScroll = true }
    defer { NotificationCenter.default.removeObserver(otherToken) }

    let otherEvent = try makeLineWheelEvent(at: NSPoint(x: 150, y: 120), deltaY: 2)
    NSApp.postEvent(otherEvent, atStart: true)
    let dequeued = try XCTUnwrap(
      NSApp.nextEvent(
        matching: .scrollWheel, until: .distantPast,
        inMode: RunLoop.Mode(rawValue: "OrbeTestDequeueOnly"), dequeue: true))
    otherWindow.sendEvent(dequeued)
    XCTAssertTrue(
      sawOtherWillStartLiveScroll, "前提: 他ウィンドウのスクロールビューがライブスクロールを開始する")
    XCTAssertEqual(
      NSApp.currentEvent?.type, .scrollWheel,
      "前提: 他ウィンドウのホイールイベントが NSApp.currentEvent に残っている")
    XCTAssertEqual(
      pending.documentVisibleRect.minY, 0,
      "前提: 他ウィンドウへのホイール後もエクスプローラーの保留復元は未適用のまま")

    NotificationCenter.default.post(
      name: NSScrollView.didLiveScrollNotification, object: otherScroll)

    pending.contentView.scroll(to: NSPoint(x: 0, y: 12))
    pending.reflectScrolledClipView(pending.contentView)
    NotificationCenter.default.post(
      name: NSView.boundsDidChangeNotification, object: pending.contentView)

    pumpMain(
      until: { abs(pending.documentVisibleRect.minY - 300) <= 1 },
      "他ウィンドウの実スクロールと非ユーザー起因の boundsDidChange が起きても保留復元が取り消されず 300 へ戻る")
    pumpMain(
      until: { otherScroll.documentVisibleRect.minY > 0 },
      "前提: 他ウィンドウのスクロールビューが実際にスクロールする")
  }
}
