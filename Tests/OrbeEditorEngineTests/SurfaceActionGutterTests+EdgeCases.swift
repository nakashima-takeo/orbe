import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 操作ガターの境界ケース（`actionGutter == nil` フォールバック罫線・単一面差し込み行のみ・
/// 不動再評価）と既知バグ再現（B3 リサイズ離し強調残留・B7 ガター除去カーソル残留）。
extension SurfaceActionGutterTests {
  /// 並列 `.gutter` で左面が `actionGutter == nil`（サブモジュール等）でも、中央 52pt の左右 1px 罫線が
  /// 帯の区間（`holes`）を除いて描かれる。
  func testPairedCentralGutterFallbackBordersWhenLeftHasNoActionGutter() throws {
    let pairSize = CGSize(width: 200, height: 220)
    let left = try open("a0\na1\na2\na3\na4\na5\n", name: "a.txt", size: pairSize, placed: false)
    let right = try open("b0\nb1\nb2\nb3\nb4\nb5\n", name: "b.txt", size: pairSize, placed: false)
    let rowBand = RowBand(height: 24, background: purple)
    left.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [rowBand]),
      rows: SurfaceRows(insertions: [RowInsertion(line: 1, content: .rowBand(0))]))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [rowBand]),
      rows: SurfaceRows(insertions: [RowInsertion(line: 1, content: .rowBand(0))]))
    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(width: 52, color: yellow, hitWidth: 52, style: .gutter))
    let shot = try setup.stack.pixelShot()
    let line0Mid = left.surface.config.lineHeight * 0.5
    let bandMid = CGFloat(left.surface.rows.top(ofBlock: 0)) + 12
    XCTAssertEqual(shot.rgb(pairSize.width + 0.5, line0Mid), [255, 255, 0], "フォールバック左 1px 線")
    XCTAssertEqual(shot.rgb(pairSize.width + 51.5, line0Mid), [255, 255, 0], "フォールバック右 1px 線")
    XCTAssertEqual(
      shot.rgb(pairSize.width + 0.5, bandMid), [153, 0, 204],
      "フォールバック線は RowBand を貫通しない")
  }

  /// 単一面で差し込み行のみ表示（`visibleRows == nil`）でもガターが描かれてクリックでき、
  /// 単一面上の不動ポインタが `setPresentation` 差し替え後に新ボタンへ即座に切り替わる。
  func testSingleSurfaceInsertedOnlyGutterAndStationaryReevaluation() throws {
    let size = CGSize(width: 320, height: 140)
    let opened = try open("only\n", name: "a.txt", size: size)
    let window = PointerWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.answersAsKey = true
    window.contentView = opened.surface.placed.view
    addTeardownBlock { @MainActor in window.contentView = nil }
    opened.surface.placeStateDidChange(size: size, scale: 2, visible: false)

    let old = InsertedText()
    _ = old.lines((0..<12).map { "del \($0)" })
    let target = ActionGutterRecorder()
    let pres = SurfacePresentation(
      showsMinimap: false, numberColumns: 2, showsMarks: false, actionGutter: makeGutter())
    let insertedLines = (0..<12).map { idx in
      InsertedLine(
        line: idx, source: 0, gutterFill: 0,
        gutterButtons: idx == 0 ? GutterButtons(trailing: GutterButton(id: 50, style: 0)) : nil)
    }
    opened.surface.setPresentation(
      pres,
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 0, content: .lines(insertedLines))],
        sources: [old], actionGutterTarget: target))

    let view = opened.surface.placed.view
    let pt = CGPoint(x: 38, y: opened.surface.topInset + opened.surface.config.lineHeight * 0.5)
    let shot = try pixelShot(opened)
    XCTAssertEqual(shot.rgb(30, pt.y), [255, 0, 0], "差し込み行のみの可視範囲でもガターボタンを描く")

    window.pointer = view.convert(pt, to: nil)
    view.refreshPointer()
    opened.surface.setPresentation(
      pres,
      rows: SurfaceRows(
        insertions: [
          RowInsertion(
            line: 0,
            content: .lines([
              InsertedLine(
                line: 0, source: 0, gutterFill: 1,
                gutterButtons: GutterButtons(trailing: GutterButton(id: 60, style: 1)))
            ]))
        ],
        sources: [old], actionGutterTarget: target))
    let hoveredAfter = try pixelShot(opened)
    XCTAssertEqual(hoveredAfter.rgb(30, pt.y), [255, 255, 0], "単一面でも不動ポインタが新ボタンのホバー色へ切替")
    try clickMouse(view: view, window: window, at: pt)
    XCTAssertEqual(target.pressed, [60])
  }

  /// [バグ疑い B3] 並列リサイズドラッグで余白外（RowBand 上など）へ動かして離したとき、強調線が消えるべき。
  func testPairedDividerDragReleaseOutsideMarginClearsHighlight() throws {
    let pairSize = CGSize(width: 200, height: 260)
    let env = try makePriorityPairStack(pairSize: pairSize, target: ActionGutterRecorder())
    let (left, setup) = (env.left, env.setup)
    let view = setup.stack.place.view
    let lineH = left.surface.config.lineHeight
    let marginPt = CGPoint(x: pairSize.width + 26, y: lineH * 0.5)
    let rowBandPt = CGPoint(
      x: pairSize.width + 26, y: CGFloat(left.surface.rows.top(ofBlock: 0)) + 12)

    movePointer(setup, to: marginPt)
    try dispatchMouse(view: view, window: setup.window, type: .leftMouseDown, at: marginPt)
    setup.window.pointer = view.convert(rowBandPt, to: nil)
    try dispatchMouse(view: view, window: setup.window, type: .leftMouseDragged, at: rowBandPt)
    try dispatchMouse(view: view, window: setup.window, type: .leftMouseUp, at: rowBandPt)
    setup.stack.flush()

    let shot = try setup.stack.pixelShot()
    XCTExpectFailure(
      "バグ疑い B3: MetalSurfaceStack.mouseUp(.divider) が refreshPointer() を呼ばず"
        + " 旧 pointer で再評価するため強調が固着する"
    ) {
      XCTAssertNotEqual(
        shot.rgb(pairSize.width + 0.5, lineH * 0.5), [255, 0, 0],
        "RowBand 上でリサイズドラッグを離した後は強調線が消えるべき")
    }
  }

  /// [バグ疑い B7] 単一面でガターボタンホバー中に `actionGutter` を外したとき、ポインタが再評価されるべき。
  func testRemovingActionGutterRefreshesPointerCursor() throws {
    let size = CGSize(width: 320, height: 140)
    let opened = try open("a0\na1\n", name: "a.txt", size: size)
    let window = PointerWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.answersAsKey = true
    window.contentView = opened.surface.placed.view
    addTeardownBlock { @MainActor in window.contentView = nil }
    opened.surface.placeStateDidChange(size: size, scale: 2, visible: false)

    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, actionGutter: makeGutter()),
      rows: SurfaceRows(spans: [
        LineSpan(line: 0, gutterButtons: GutterButtons(trailing: GutterButton(id: 1, style: 0))),
        LineSpan(line: 1),
      ]))
    let view = opened.surface.placed.view
    let pt = CGPoint(x: 38, y: opened.surface.topInset + opened.surface.config.lineHeight * 0.5)
    window.pointer = view.convert(pt, to: nil)
    view.refreshPointer()
    XCTAssertEqual(NSCursor.current, NSCursor.pointingHand, "前提: ガターボタン上で指カーソル")

    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, actionGutter: nil),
      rows: SurfaceRows())
    XCTExpectFailure(
      "バグ疑い B7: placePresentation が先に gutterButtonHover=nil するため"
        + " refreshPointer の guard が false になりカーソルが戻らない"
    ) {
      XCTAssertNotEqual(NSCursor.current, NSCursor.pointingHand, "ガター除去後に指カーソルが解除されるべき")
    }
  }
}
