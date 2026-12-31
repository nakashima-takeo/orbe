import AppKit
import XCTest

@testable import Orbe

extension RowListTests {
  func testOnlyTheShownThumbIsGrabbedAndItFollowsTheDrag() {
    let hosted = host()
    let rows = hosted.rows
    let thumb = rows.scrollbar
    func inParent(_ point: NSPoint) -> NSPoint { rows.superview!.convert(point, from: rows) }
    var onThumb: NSPoint { inParent(NSPoint(x: thumb.frame.midX, y: thumb.frame.midY)) }
    XCTAssertFalse(rows.hitTest(onThumb) === thumb, "消えているつまみは当たらない")

    scroll(hosted, by: 1)
    XCTAssertTrue(rows.hitTest(onThumb) === thumb, "位置が変わると見えて当たる")
    let band = inParent(NSPoint(x: thumb.frame.midX, y: thumb.frame.maxY + rowHeight))
    XCTAssertTrue(
      rows.hitTest(band)?.isDescendant(of: hosted.list) == true, "帯のつまみの外は行へ通る")

    thumb.hover(true)
    let start = thumb.centerInWindow
    let drag = NSPoint(x: start.x, y: start.y - 8)
    let top = thumb.frame.minY
    thumb.mouseDown(with: .mouse(.leftMouseDown, at: start, in: hosted.window))
    thumb.mouseDragged(with: .mouse(.leftMouseDragged, at: drag, in: hosted.window))
    let frame = thumb.frame
    let position = rows.contentView.bounds.minY
    XCTAssertGreaterThan(position, 1)
    XCTAssertEqual(frame.minY - top, 8, accuracy: 0.5, "ドラッグに合わせてつまみが 8pt 移動")
    let center = NSPoint(x: frame.midX, y: frame.midY)
    XCTAssertIdentical(thumb.hitTest(center), thumb)
    let outside = NSPoint(x: drag.x + 40, y: drag.y)
    thumb.mouseUp(with: .mouse(.leftMouseUp, at: outside, in: hosted.window))
    XCTAssertNil(thumb.hitTest(center), "一覧外での解放直後はつまみの当たりなし")
    let next = NSPoint(x: drag.x, y: drag.y - 8)
    thumb.mouseDragged(with: .mouse(.leftMouseDragged, at: next, in: hosted.window))
    XCTAssertEqual(rows.contentView.bounds.minY, position, "解放後は一覧の位置を維持")
    XCTAssertEqual(thumb.frame, frame, "解放後はつまみの位置を維持")
  }

  func testRightAndControlClicksOnTheThumbDoNotStartADrag() {
    let hosted = host()
    let thumb = hosted.rows.scrollbar
    thumb.hover(true)
    let point = thumb.centerInWindow
    let drag = NSPoint(x: point.x, y: point.y - 8)
    let moved = NSEvent.mouse(.leftMouseDragged, at: drag, in: hosted.window)
    thumb.rightMouseDown(with: .mouse(.rightMouseDown, at: point, in: hosted.window))
    thumb.mouseDragged(with: moved)
    XCTAssertEqual(hosted.list.visibleRect.minY, 0, "右クリックではドラッグを開始しない")
    let center = NSPoint(x: thumb.bounds.midX, y: thumb.bounds.midY)
    thumb.mouseDown(with: thumb.mouseEvent(.leftMouseDown, at: center, modifierFlags: .control))
    thumb.mouseDragged(with: moved)
    XCTAssertEqual(hosted.list.visibleRect.minY, 0, "⌃クリックではドラッグを開始しない")
    thumb.mouseDown(with: .mouse(.leftMouseDown, at: point, in: hosted.window))
    thumb.mouseDragged(with: moved)
    XCTAssertGreaterThan(hosted.list.visibleRect.minY, 0, "左ボタンでドラッグを開始")
    thumb.mouseUp(with: .mouse(.leftMouseUp, at: drag, in: hosted.window))
  }

  func testDetachingTheListEndsTheDragUntilTheNextPress() {
    let hosted = host()
    let rows = hosted.rows
    let thumb = rows.scrollbar
    thumb.hover(true)
    let start = thumb.centerInWindow
    let drag = NSPoint(x: start.x, y: start.y - 8)
    thumb.mouseDown(with: .mouse(.leftMouseDown, at: start, in: hosted.window))
    thumb.mouseDragged(with: .mouse(.leftMouseDragged, at: drag, in: hosted.window))
    let position = rows.contentView.bounds.minY
    XCTAssertGreaterThan(position, 0, "取り外し前のドラッグに追従")

    hosted.window.contentView = nil
    hosted.window.contentView = rows
    rows.layoutSubtreeIfNeeded()
    XCTAssertEqual(rows.contentView.bounds.minY, position)
    thumb.hover(true)
    let next = thumb.centerInWindow
    let end = NSPoint(x: next.x, y: next.y - 8)
    let moved = NSEvent.mouse(.leftMouseDragged, at: end, in: hosted.window)
    thumb.mouseDragged(with: moved)
    XCTAssertEqual(rows.contentView.bounds.minY, position, "再押下まで縦位置を維持")
    thumb.mouseDown(with: .mouse(.leftMouseDown, at: next, in: hosted.window))
    thumb.mouseDragged(with: moved)
    XCTAssertGreaterThan(rows.contentView.bounds.minY, position, "再押下後のドラッグに追従")
    thumb.mouseUp(with: .mouse(.leftMouseUp, at: end, in: hosted.window))
  }

  func testMovingThePointerOverAReplacedListShowsTheThumb() {
    let hosted = host()
    let rows = hosted.rows
    let thumb = rows.scrollbar
    scroll(hosted, by: rowHeight)
    let point = NSPoint(x: thumb.frame.midX, y: thumb.frame.midY)
    XCTAssertIdentical(thumb.hitTest(point), thumb, "ポインタ外でのスクロール直後は表示")
    hosted.window.contentView = nil
    hosted.window.contentView = rows
    XCTAssertNil(thumb.hitTest(point), "再接続直後は非表示")
    rows.layoutSubtreeIfNeeded()
    let onThumb = rows.superview!.convert(point, from: rows)
    rows.mouseMoved(with: .mouse(.mouseMoved, at: NSPoint(x: 100, y: 300), in: hosted.window))
    XCTAssertNotIdentical(rows.hitTest(onThumb), thumb, "一覧外では非表示")
    rows.mouseMoved(with: .mouse(.mouseMoved, at: rows.centerInWindow, in: hosted.window))
    XCTAssertIdentical(rows.hitTest(onThumb), thumb, "一覧内では表示")
  }

  func testReattachingTheListAfterReleasingTheBottomGapKeepsTheThumbHidden() {
    let hosted = hostWithABottomGap()
    let thumb = hosted.rows.scrollbar
    var center: NSPoint { NSPoint(x: thumb.frame.midX, y: thumb.frame.midY) }
    thumb.hover(true)
    XCTAssertIdentical(thumb.hitTest(center), thumb, "取り外し前のホバーで表示")

    hosted.window.contentView = nil
    hosted.window.contentView = hosted.rows
    XCTAssertEqual(hosted.list.frame.height, 9 * rowHeight + rowHeight, "行の固定解除で末尾の空きを解消")
    XCTAssertEqual(hosted.list.visibleRect.minY, 100, "末尾に合わせた位置補正")
    XCTAssertNil(thumb.hitTest(center), "再接続直後はつまみの当たりなし")
    scroll(hosted, by: -rowHeight)
    XCTAssertIdentical(thumb.hitTest(center), thumb, "再接続後の最初のスクロールで表示")
  }

  func testASelectionRevealedBeforeTheListHasASizeIsShownOnceItDoes() {
    for (selection, check) in [(50, "見えるところまで"), (0, "先頭の行は欠けない")] {
      let source = Source()
      let rows = RowList(source: source, rowHeight: rowHeight)
      rows.update(
        rowsVersion: 0, selection: selection, emoji: nil, wantsFocus: false)
      rows.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
      rows.tile()
      let thumb = rows.scrollbar
      let point = NSPoint(x: thumb.frame.midX, y: thumb.frame.midY)
      XCTAssertNil(thumb.hitTest(point), "初期選択の復元では非表示")
      thumb.hover(true)
      XCTAssertIdentical(thumb.hitTest(point), thumb, "復元位置でホバーすると表示")
      if selection == 0 {
        XCTAssertEqual(rows.list.visibleRect.minY, 0, check)
      } else {
        XCTAssertEqual(
          rows.list.visibleRect.maxY, CGFloat(selection + 1) * rowHeight, accuracy: 0.5, check)
      }
    }
  }

  func testReusingTheListShowsTheThumbOnlyAfterRestoringTheInitialSelection() {
    for waitsForHeight in [false, true] {
      let hosted = host()
      let rows = hosted.rows
      let thumb = rows.scrollbar
      var hitsThumb: Bool {
        thumb.hitTest(NSPoint(x: thumb.frame.midX, y: thumb.frame.midY)) === thumb
      }
      func select(_ row: Int, version: Int) {
        rows.update(
          rowsVersion: 0, selection: row, revealVersion: version, emoji: nil, wantsFocus: false)
      }
      select(0, version: 0)
      scroll(hosted, by: rowHeight)
      XCTAssertTrue(hitsThumb, "初回表示中のスクロールで表示")
      hosted.window.contentView = nil
      if waitsForHeight {
        rows.setFrameSize(NSSize(width: rows.frame.width, height: 0))
        rows.tile()
        XCTAssertEqual(rows.contentSize.height, 0)
      } else {
        hosted.window.contentView = rows
        XCTAssertGreaterThan(rows.contentSize.height, 0)
      }

      select(50, version: 1)
      if waitsForHeight { hosted.window.contentView = rows }
      rows.tile()
      let timing = waitsForHeight ? "高さ確定待ちあり" : "高さ確定待ちなし"
      XCTAssertEqual(hosted.list.visibleRect.maxY, 51 * rowHeight, accuracy: 0.5, timing)
      XCTAssertGreaterThan(thumb.frame.minY, 0, "復元位置でつまみを計測")
      XCTAssertFalse(hitsThumb, "\(timing)の初期選択の復元直後は非表示")

      select(80, version: 2)
      XCTAssertEqual(hosted.list.visibleRect.maxY, 81 * rowHeight, accuracy: 0.5, timing)
      XCTAssertTrue(hitsThumb, "\(timing)の次の選択移動で表示")
    }
  }

  func testTheThumbAppearsOnlyWhenThePositionChanges() {
    let track = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    let thumb = SidebarScrollbar()
    track.addSubview(thumb)
    var hitsThumb: Bool {
      track.hitTest(NSPoint(x: thumb.frame.midX, y: thumb.frame.midY)) === thumb
    }

    thumb.reflect(.init(position: 40, total: 1000, visible: 100))
    XCTAssertFalse(hitsThumb, "先頭以外での初回表示")
    thumb.reflect(.init(position: 40, total: 1200, visible: 100))
    XCTAssertFalse(hitsThumb, "全体の長さだけが変化")
    thumb.reflect(.init(position: 40, total: 1200, visible: 200))
    XCTAssertFalse(hitsThumb, "見えている長さだけが変化")
    thumb.reflect(.init(position: 60, total: 1200, visible: 200))
    XCTAssertTrue(hitsThumb, "位置の変化でつまみが操作可能")
  }
}
