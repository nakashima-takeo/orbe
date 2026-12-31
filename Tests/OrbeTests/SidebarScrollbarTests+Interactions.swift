import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SidebarScrollbarTests {
  func testHorizontalDraggingAndReturningToThePressHeightPreserveTheTreePosition() throws {
    let tree = try hostTree()
    let initial: CGFloat = 1
    let start = pointOnThumb(thumbFrame(tree, at: initial))
    hover(tree, start)
    move(tree, to: initial)
    XCTAssertEqual(tree.scroll.documentVisibleRect.minY, initial)
    let parent = try XCTUnwrap(tree.scroll.superview)
    let thumb = try XCTUnwrap(
      tree.scroll.hitTest(parent.convert(start, from: nil)) as? SidebarScrollbar)
    XCTAssertEqual(thumb.frame.minY, tree.scroll.bounds.minY, "つまみの描画位置は上端に丸められる")
    let scroll = try XCTUnwrap(thumb.onScroll)
    let verticalDrag = try XCTUnwrap(thumb.onVerticalDrag)
    var requests = 0
    var verticalDrags = 0
    thumb.onScroll = { position in
      requests += 1
      scroll(position)
    }
    thumb.onVerticalDrag = {
      verticalDrags += 1
      verticalDrag()
    }
    defer {
      thumb.onScroll = scroll
      thumb.onVerticalDrag = verticalDrag
    }

    tree.send(.leftMouseDown, at: start)
    let horizontal = NSPoint(x: start.x - 40, y: start.y)
    tree.send(.leftMouseDragged, at: horizontal)
    XCTAssertEqual(requests, 0, "横方向の移動ではスクロール要求なし")
    XCTAssertEqual(verticalDrags, 0)
    XCTAssertEqual(tree.scroll.documentVisibleRect.minY, initial)
    let down = NSPoint(x: horizontal.x, y: start.y - 8)
    tree.send(.leftMouseDragged, at: down)
    XCTAssertGreaterThan(tree.scroll.documentVisibleRect.minY, initial)
    XCTAssertEqual(verticalDrags, 1)
    tree.send(.leftMouseDragged, at: NSPoint(x: start.x, y: down.y))
    XCTAssertEqual(verticalDrags, 1, "縦移動後の水平移動では縦ドラッグの通知なし")
    XCTAssertEqual(requests, 1)
    tree.send(.leftMouseDragged, at: start)
    XCTAssertEqual(tree.scroll.documentVisibleRect.minY, initial, "押下時の高さで元の縦位置に復帰")
    XCTAssertEqual(verticalDrags, 2)
    XCTAssertEqual(requests, 2)
    tree.send(.leftMouseUp, at: start)

    tree.pane.filesPanel = .search
    pumpMain(until: { tree.pane.searchResults.window === tree.window }, "検索結果の一覧の表示")
    tree.pane.showExplorer()
    tree.pane.sideHost.layoutSubtreeIfNeeded()
    let rebuilt = try XCTUnwrap(scrollView(in: tree.pane.sideHost))
    XCTAssertNotIdentical(rebuilt, tree.scroll)
    nextTurn()
    XCTAssertEqual(rebuilt.documentVisibleRect.minY, initial, "再表示後も押下時の縦位置を維持")
  }

  func testDraggingDuringTheRubberBandRequestsScrollingOnlyForInwardMovement() {
    for (name, position) in [("上端", CGFloat(-30)), ("下端", CGFloat(900))] {
      let inward: CGFloat = position < 0 ? 8 : -8
      let track = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
      let thumb = SidebarScrollbar()
      track.addSubview(thumb)
      let metrics = SidebarScrollbar.Metrics(position: position, total: 1000, visible: 200)
      thumb.reflect(metrics)
      thumb.hover(true)
      var requests: [CGFloat] = []
      thumb.onScroll = { requests.append($0) }

      let start = NSPoint(x: thumb.frame.midX, y: thumb.frame.midY)
      XCTAssertIdentical(thumb.hitTest(start), thumb, "\(name)でのホバー中の当たり判定")
      let horizontal = NSPoint(x: start.x - 40, y: start.y)
      let outside = NSPoint(x: start.x, y: start.y + inward)
      let inside = NSPoint(x: start.x, y: start.y - inward)
      thumb.mouseDown(with: track.mouseEvent(.leftMouseDown, at: start))
      thumb.mouseDragged(with: track.mouseEvent(.leftMouseDragged, at: horizontal))
      XCTAssertEqual(requests, [], "\(name)を越えた位置での横方向の移動ではスクロール要求なし")
      thumb.mouseDragged(with: track.mouseEvent(.leftMouseDragged, at: outside))
      XCTAssertEqual(requests, [], "\(name)を越えた位置から外向きの移動ではスクロール要求なし")
      thumb.mouseDragged(with: track.mouseEvent(.leftMouseDragged, at: inside))
      XCTAssertEqual(
        requests, [metrics.geometry.position(afterDragging: inward)],
        "\(name)を越えた位置から一覧の内側への縦方向の移動でスクロール要求")
      thumb.mouseUp(with: track.mouseEvent(.leftMouseUp, at: inside))
    }
  }

  func testLeavingTheTreeKeepsTheThumbOnlyUntilThePressEnds() throws {
    let tree = try hostTree()
    let thumb = thumbFrame(tree, at: 0)
    let point = pointOnThumb(thumb)
    let local = tree.pane.convert(point, from: nil)
    let outside = NSPoint(x: thumb.maxX + 40, y: point.y)

    movePointer(tree.pane, to: local, over: tree.pane.sideHost)
    XCTAssertTrue(try hitsThumb(tree.scroll))
    movePointerOut(tree.pane, from: local, over: tree.pane.sideHost)
    XCTAssertFalse(try hitsThumb(tree.scroll), "通常の退出直後はつまみの当たりなし")

    movePointer(tree.pane, to: local, over: tree.pane.sideHost)
    XCTAssertTrue(try hitsThumb(tree.scroll))
    tree.send(.leftMouseDown, at: point)
    tree.send(.leftMouseDragged, at: outside)
    movePointerOut(tree.pane, from: local, over: tree.pane.sideHost)
    XCTAssertTrue(try hitsThumb(tree.scroll), "押下中の退出後もつまみの当たりを維持")
    tree.send(.leftMouseUp, at: outside)
    XCTAssertFalse(try hitsThumb(tree.scroll), "一覧外での解放直後はつまみの当たりなし")
  }

  func testOnlyRowsOutsideTheTreeThumbReceiveRightAndControlClickMenuRequests() throws {
    let tree = try hostTree()
    let thumb = thumbFrame(tree, at: 100)
    let point = pointOnThumb(thumb)
    let band = NSPoint(x: point.x, y: thumb.minY - Theme.Layout.editorRow)
    hover(tree, point)
    move(tree, to: 100)
    _ = try tree.rowID(at: point)
    _ = try tree.rowID(at: band)
    let host = tree.pane.sideHost
    let original = host.menuAt
    var requests: [NSPoint] = []
    host.menuAt = { point in
      requests.append(point)
      return nil
    }
    defer { host.menuAt = original }

    func check(_ action: String, click: (NSPoint) -> Void) throws {
      requests.removeAll()
      XCTAssertTrue(try hitsThumb(tree.scroll))
      click(point)
      XCTAssertTrue(requests.isEmpty, "つまみ上の\(action)では行メニューの問い合わせなし")
      click(band)
      XCTAssertTrue(
        requests.contains(host.convert(band, from: nil)), "帯のつまみ外の行では\(action)でメニューを照会")
    }
    try check("右クリック") { deliverRightClick(at: $0, in: tree.window) }
    try check("⌃クリック") { deliverClick(at: $0, in: tree.window, modifierFlags: .control) }
  }

  func testPressingTheTreeThumbDoesNotSelectTheRowUnderIt() throws {
    let tree = try hostTree()
    let point = pointOnThumb(thumbFrame(tree, at: 100))
    hover(tree, point)
    move(tree, to: 100)
    let expected = try tree.rowID(at: point)
    deliverClick(at: point, in: tree.window)
    XCTAssertNil(tree.pane.tree.selected, "つまみの押下で下の行は未選択")
    movePointerOut(tree.pane, from: tree.pane.convert(point, from: nil), over: tree.pane.sideHost)
    deliverClick(at: point, in: tree.window)
    XCTAssertEqual(tree.pane.tree.selected, expected, "つまみの非表示時は同じ位置で行を選択")
  }

  func testClickingUnderTheDraggedThumbSelectsTheRowImmediatelyAfterReleaseOutside() throws {
    let tree = try hostTree()
    let thumb = thumbFrame(tree, at: 100)
    let start = pointOnThumb(thumb)
    hover(tree, start)
    move(tree, to: 100)
    tree.send(.leftMouseDown, at: start)
    let drag = NSPoint(x: start.x, y: start.y - thumb.height)
    tree.send(.leftMouseDragged, at: drag)
    let offset = tree.scroll.documentVisibleRect.minY
    XCTAssertGreaterThan(offset, 100)
    pumpMain(
      until: {
        let rows = tree.pane.explorerLayout.rows
        return abs(rows.viewport.minY - rows.contentTop - offset) < 1
      }, "ドラッグ後の行の配置")
    let afterThumb = thumbFrame(tree, at: offset)
    XCTAssertLessThan(afterThumb.midY, thumb.minY)
    let point = pointOnThumb(afterThumb)
    let parent = try XCTUnwrap(tree.scroll.superview)
    XCTAssertTrue(tree.scroll.hitTest(parent.convert(point, from: nil)) is SidebarScrollbar)
    let expected = try tree.rowID(at: point)
    let outside = NSPoint(x: afterThumb.maxX + 40, y: afterThumb.midY)
    tree.send(.leftMouseUp, at: outside)
    deliverClick(at: point, in: tree.window)
    XCTAssertEqual(tree.pane.tree.selected, expected, "一覧外で離した直後のつまみの位置で行を選択")
  }

  func testPressingTheBandOutsideTheTreeThumbSelectsTheRow() throws {
    let tree = try hostTree()
    let position: CGFloat = 100
    let thumb = thumbFrame(tree, at: position)
    let band = NSPoint(x: thumb.minX + 2, y: thumb.minY - Theme.Layout.editorRow)
    let point = pointOnThumb(thumb)
    hover(tree, point)
    move(tree, to: position)
    let expected = try tree.rowID(at: band)
    deliverClick(at: point, in: tree.window)
    XCTAssertTrue(try hitsThumb(tree.scroll), "一覧内で離した直後もつまみを表示")
    deliverClick(at: band, in: tree.window)
    XCTAssertEqual(tree.pane.tree.selected, expected, "一覧内で離した直後に帯のつまみの外で行を選択")
  }
}
