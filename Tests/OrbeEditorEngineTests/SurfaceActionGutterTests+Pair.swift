import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfaceActionGutterTests {
  func testPairedFoldBandSpansWholeWidthWithContinuousHoverAndCenterClick() throws {
    let pairSize = CGSize(width: 200, height: 240)
    let text = (0..<20).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let left = try open(text, name: "a.txt", size: pairSize, placed: false)
    let right = try open(text, name: "b.txt", size: pairSize, placed: false)
    let foldBand = FoldBand(
      height: 22, background: blue, hoverBackground: green, lineColor: yellow, lineWidth: 1,
      label: FoldBandLabel(
        leading: 8, imageSize: 10, image: solidImage(size: 10, color: red),
        hoverImage: solidImage(size: 10, color: yellow), spacing: 6,
        font: NSFont.systemFont(ofSize: 11, weight: .semibold), color: white, hoverColor: magenta,
        text: FoldBandText { "\($0) lines" }))
    let foldTarget = FoldRecorder()
    left.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, foldBand: foldBand, actionGutter: makeGutter()),
      rows: SurfaceRows(folds: [2..<12], foldTarget: foldTarget))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [2..<12], foldTarget: foldTarget))

    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(
        width: 52, color: yellow, hitWidth: 52,
        highlight: StackLayout.DividerHighlight(color: red, width: 1), style: .gutter))
    let view = setup.stack.place.view
    let bandTopY = CGFloat(left.surface.rows.top(ofBand: 0))
    let bandMidY = bandTopY + 11
    let leftX: CGFloat = 150
    let centerX = pairSize.width + 26
    let rightX = pairSize.width + 52 + 100
    let iconMidX: CGFloat = 13

    let normal = try setup.stack.pixelShot()
    XCTAssertEqual(normal.rgb(leftX, bandMidY), [0, 0, 255])
    XCTAssertEqual(normal.rgb(pairSize.width + 0.5, bandMidY), [0, 0, 255], "中央左線が畳み帯を貫通しない")
    XCTAssertEqual(normal.rgb(centerX, bandMidY), [0, 0, 255])
    XCTAssertEqual(normal.rgb(rightX, bandMidY), [0, 0, 255])
    XCTAssertEqual(normal.rgb(iconMidX, bandMidY), [255, 0, 0], "通常時の畳み帯アイコン（赤）")
    let labelY = (bandTopY + 4)..<(bandTopY + 18)
    XCTAssertTrue(
      hasBandInk(normal, x: 24..<100, y: labelY) { $0[0] > 180 && $0[1] > 180 && $0[2] > 180 },
      "通常時の畳み帯ラベル文字（白）が描かれる")

    for (label, x) in [("左面", leftX), ("中央 52pt", centerX), ("右面", rightX)] {
      setup.window.pointer = view.convert(CGPoint(x: x, y: bandMidY), to: nil)
      view.refreshPointer()
      XCTAssertEqual(left.surface.drawn.foldHover, 0, "\(label) ホバーで left.foldHover == 0")
      XCTAssertFalse(setup.stack.place.box.read { $0.dividerHighlighted }, "\(label) で境強調は付かない")
      let hovered = try setup.stack.pixelShot()
      XCTAssertEqual(hovered.rgb(leftX, bandMidY), [0, 255, 0], "\(label) ホバーで左面帯が緑")
      XCTAssertEqual(hovered.rgb(centerX, bandMidY), [0, 255, 0], "\(label) ホバーで中央帯が緑")
      XCTAssertEqual(hovered.rgb(rightX, bandMidY), [0, 255, 0], "\(label) ホバーで右面帯が緑")
      XCTAssertEqual(hovered.rgb(iconMidX, bandMidY), [255, 255, 0], "\(label) ホバーでアイコンが黄へ切替")
      XCTAssertTrue(
        hasBandInk(hovered, x: 24..<100, y: labelY) { $0[0] > 180 && $0[2] > 180 },
        "\(label) ホバーでラベル文字がマゼンタへ切替")
    }

    let centerPt = CGPoint(x: centerX, y: bandMidY)
    XCTAssertTrue(view.takesNoFocus(at: centerPt))
    try dispatchMouse(view: view, window: setup.window, type: .leftMouseDown, at: centerPt)
    try dispatchMouse(view: view, window: setup.window, type: .leftMouseUp, at: centerPt)
    XCTAssertEqual(foldTarget.pressed, [0])
  }

  private func hasBandInk(
    _ shot: PixelShot, x: Range<CGFloat>, y: Range<CGFloat>, matching: ([Int]) -> Bool
  ) -> Bool {
    stride(from: y.lowerBound, to: y.upperBound, by: 1).contains { py in
      stride(from: x.lowerBound, to: x.upperBound, by: 1).contains { matching(shot.rgb($0, py)) }
    }
  }

  func testPRLineDividerPairedFoldBandHasNoRegression() throws {
    let pairSize = CGSize(width: 200, height: 220)
    let text = (0..<15).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let left = try open(text, name: "a.txt", size: pairSize, placed: false)
    let right = try open(text, name: "b.txt", size: pairSize, placed: false)
    let foldBand = FoldBand(
      height: 22, background: blue, hoverBackground: green, lineColor: yellow, lineWidth: 1,
      label: nil)
    let foldTarget = FoldRecorder()
    left.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [2..<10], foldTarget: foldTarget))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [2..<10], foldTarget: foldTarget))

    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(
        width: 1, color: yellow, hitWidth: 8,
        highlight: StackLayout.DividerHighlight(color: red, width: 3), style: .line))
    let view = setup.stack.place.view
    let bandMidY = CGFloat(left.surface.rows.top(ofBand: 0)) + 11
    let dividerX = pairSize.width + 0.5

    let normal = try setup.stack.pixelShot()
    XCTAssertEqual(normal.rgb(dividerX, bandMidY), [0, 0, 255], "1px 境線が畳み帯を貫通しない")

    setup.window.pointer = view.convert(CGPoint(x: dividerX, y: bandMidY), to: nil)
    view.refreshPointer()
    XCTAssertEqual(left.surface.drawn.foldHover, 0)
    XCTAssertFalse(setup.stack.place.box.read { $0.dividerHighlighted }, "畳み帯上はリサイズ境より優先")
    let hovered = try setup.stack.pixelShot()
    XCTAssertEqual(hovered.rgb(dividerX, bandMidY), [0, 255, 0])

    try dispatchMouse(
      view: view, window: setup.window, type: .leftMouseDown, at: CGPoint(x: dividerX, y: bandMidY))
    try dispatchMouse(
      view: view, window: setup.window, type: .leftMouseUp, at: CGPoint(x: dividerX, y: bandMidY))
    XCTAssertEqual(foldTarget.pressed, [0])
  }

  func testCentralGutterHitPriorityDividerHighlightAndHolesExclusion() throws {
    let pairSize = CGSize(width: 200, height: 260)
    let gutterTarget = ActionGutterRecorder()
    let env = try makePriorityPairStack(pairSize: pairSize, target: gutterTarget)
    let (left, right, setup) = (env.left, env.right, env.setup)
    let (stack, view) = (setup.stack, setup.stack.place.view)
    let lineH = left.surface.config.lineHeight
    let splitLeft = pairSize.width
    let buttonPt = CGPoint(x: splitLeft + 14, y: lineH * 0.5)
    let marginPt = CGPoint(x: splitLeft + 26, y: lineH * 0.5)
    let rowBandPt = CGPoint(x: splitLeft + 26, y: CGFloat(left.surface.rows.top(ofBlock: 0)) + 12)
    let foldBandPt = CGPoint(x: splitLeft + 26, y: CGFloat(left.surface.rows.top(ofBand: 0)) + 11)
    let belowFoldY = CGFloat(left.surface.rows.y(ofLine: 12)) + lineH * 0.5

    XCTAssertTrue(view.takesNoFocus(at: rowBandPt))
    XCTAssertEqual(stack.cursor(at: rowBandPt), NSCursor.arrow)
    movePointer(setup, to: rowBandPt)
    XCTAssertFalse(stack.place.box.read { $0.dividerHighlighted })
    try dragMouse(
      view: view, window: setup.window, from: rowBandPt,
      to: CGPoint(x: rowBandPt.x + 20, y: rowBandPt.y))
    XCTAssertTrue(setup.delegate.draggedTo.isEmpty, "RowBand 上のドラッグはリサイズを起こさない")

    XCTAssertTrue(view.takesNoFocus(at: buttonPt))
    XCTAssertEqual(stack.cursor(at: buttonPt), NSCursor.pointingHand)
    movePointer(setup, to: buttonPt)
    XCTAssertEqual(left.surface.drawn.gutterButtonHover, 31)
    XCTAssertFalse(stack.place.box.read { $0.dividerHighlighted })
    try clickMouse(view: view, window: setup.window, at: buttonPt)
    XCTAssertEqual(gutterTarget.pressed, [31])
    try dragMouse(view: view, window: setup.window, from: buttonPt, to: marginPt)
    XCTAssertEqual(gutterTarget.pressed, [31], "ボタン上で押して外で離せば発火しない")

    XCTAssertEqual(stack.cursor(at: marginPt), NSCursor.resizeLeftRight)
    movePointer(setup, to: marginPt)
    XCTAssertNil(left.surface.drawn.gutterButtonHover)
    XCTAssertTrue(stack.place.box.read { $0.dividerHighlighted })
    let highlighted = try stack.pixelShot()
    XCTAssertEqual(highlighted.rgb(splitLeft + 0.5, lineH * 0.5), [255, 0, 0], "強調左 1px 線")
    XCTAssertEqual(highlighted.rgb(splitLeft + 51.5, lineH * 0.5), [255, 0, 0], "強調右 1px 線")
    XCTAssertEqual(highlighted.rgb(splitLeft + 0.5, belowFoldY), [255, 0, 0], "帯より下の強調左線")
    XCTAssertEqual(
      highlighted.rgb(splitLeft + 0.5, rowBandPt.y), [153, 0, 204], "強調線は RowBand を貫通しない")
    XCTAssertEqual(
      highlighted.rgb(splitLeft + 0.5, foldBandPt.y), [0, 0, 255], "強調線は FoldBand を貫通しない")

    try dragMouse(
      view: view, window: setup.window, from: marginPt,
      to: CGPoint(x: marginPt.x + 12, y: marginPt.y))
    XCTAssertEqual(setup.delegate.draggedTo.count, 1)
    try clickMouse(view: view, window: setup.window, at: marginPt, clickCount: 2)
    XCTAssertEqual(setup.delegate.doubleClicked, 1)
    withExtendedLifetime(right) {}
  }

  struct PriorityPairEnv {
    let left: Opened
    let right: Opened
    let setup: PairStackSetup
  }

  func makePriorityPairStack(pairSize: CGSize, target: ActionGutterRecorder) throws
    -> PriorityPairEnv
  {
    let text = (0..<20).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let left = try open(text, name: "a.txt", size: pairSize, placed: false)
    let right = try open(text, name: "b.txt", size: pairSize, placed: false)
    let foldBand = FoldBand(
      height: 22, background: blue, hoverBackground: green, lineColor: darkGray, lineWidth: 0,
      label: nil)
    let rowBand = RowBand(height: 24, background: purple)
    left.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, foldBand: foldBand, rowBands: [rowBand],
        actionGutter: makeGutter()),
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 1, content: .rowBand(0))],
        spans: [
          LineSpan(
            line: 0,
            gutterButtons: GutterButtons(
              leading: GutterButton(id: 31, style: 0), trailing: GutterButton(id: 32, style: 1))),
          LineSpan(line: 1),
        ],
        folds: [3..<12], actionGutterTarget: target))
    right.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, foldBand: foldBand, rowBands: [rowBand]),
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 1, content: .rowBand(0))], folds: [3..<12]))
    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(
        width: 52, color: yellow, hitWidth: 52,
        highlight: StackLayout.DividerHighlight(color: red, width: 1), style: .gutter))
    return PriorityPairEnv(left: left, right: right, setup: setup)
  }

  func movePointer(_ setup: PairStackSetup, to point: CGPoint) {
    setup.window.pointer = setup.stack.place.view.convert(point, to: nil)
    setup.stack.place.view.refreshPointer()
    setup.stack.flush()
  }

  func clickMouse(
    view: MetalTextView, window: NSWindow, at point: CGPoint, clickCount: Int = 1
  ) throws {
    try dispatchMouse(
      view: view, window: window, type: .leftMouseDown, at: point, clickCount: clickCount)
    try dispatchMouse(
      view: view, window: window, type: .leftMouseUp, at: point, clickCount: clickCount)
  }

  private func dragMouse(
    view: MetalTextView, window: NSWindow, from start: CGPoint, to end: CGPoint
  ) throws {
    try dispatchMouse(view: view, window: window, type: .leftMouseDown, at: start)
    try dispatchMouse(view: view, window: window, type: .leftMouseDragged, at: end)
    try dispatchMouse(view: view, window: window, type: .leftMouseUp, at: end)
  }

  func testStationaryPointerReevaluatesHoverAfterPresentationAndSectionReplacement() throws {
    let pairSize = CGSize(width: 200, height: 220)
    let left = try open("line0\nline1\n", name: "a.txt", size: pairSize, placed: false)
    let right = try open("line0\nline1\n", name: "b.txt", size: pairSize, placed: false)
    let gutterTarget = ActionGutterRecorder()
    let leftPres = SurfacePresentation(
      showsMinimap: false, showsMarks: false, actionGutter: makeGutter())
    left.surface.setPresentation(
      leftPres,
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0, gutterButtons: GutterButtons(trailing: GutterButton(id: 100, style: 0))),
          LineSpan(line: 1),
        ],
        actionGutterTarget: gutterTarget))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false), rows: SurfaceRows())

    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(
        width: 52, color: yellow, hitWidth: 52,
        highlight: StackLayout.DividerHighlight(color: red, width: 1), style: .gutter))
    let view = setup.stack.place.view
    let trailingPt = CGPoint(x: pairSize.width + 38, y: left.surface.config.lineHeight * 0.5)
    setup.window.pointer = view.convert(trailingPt, to: nil)
    view.refreshPointer()
    XCTAssertEqual(left.surface.drawn.gutterButtonHover, 100, "初期ホバー: ＋ボタン (id=100)")

    left.surface.setPresentation(
      leftPres,
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0, gutterFill: 0,
            gutterButtons: GutterButtons(trailing: GutterButton(id: 200, style: 1))),
          LineSpan(line: 1),
        ],
        actionGutterTarget: gutterTarget))
    XCTAssertEqual(
      left.surface.drawn.gutterButtonHover, 200, "マウス不動のまま新ボタン (id=200) へホバーが移る")
    XCTAssertFalse(setup.stack.place.box.read { $0.dividerHighlighted })

    try dispatchMouse(view: view, window: setup.window, type: .leftMouseDown, at: trailingPt)
    try dispatchMouse(view: view, window: setup.window, type: .leftMouseUp, at: trailingPt)
    XCTAssertEqual(gutterTarget.pressed, [200])

    let left2 = try open("line0\nline1\n", name: "c.txt", size: pairSize, placed: false)
    left2.surface.setPresentation(leftPres, rows: SurfaceRows())
    setup.stack.setSections(
      [StackSection(id: "pair", body: .pair(left: left2.surface, right: right.surface))],
      layout: setup.stack.layout)
    setup.stack.flush()
    let afterReplace = try setup.stack.pixelShot()
    XCTAssertEqual(
      afterReplace.rgb(pairSize.width + 0.5, trailingPt.y), [255, 0, 0],
      "setSections 後の不動ポインタで余白 .divider の強調左線が描かれる")
    try clickMouse(view: view, window: setup.window, at: trailingPt)
    XCTAssertEqual(gutterTarget.pressed, [200], "差し替え後の旧ボタン座標クリックは発火しない")
  }

  func testPairGutterHoverDoesNotReenterRefreshPointer() throws {
    let pairSize = CGSize(width: 240, height: 120)
    let left = try open("line0\nline1\n", name: "a.txt", size: pairSize, placed: false)
    let right = try open("line0\nline1\n", name: "b.txt", size: pairSize, placed: false)
    left.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, actionGutter: makeGutter()),
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0, gutterFill: 0,
            gutterButtons: GutterButtons(trailing: GutterButton(id: 100, style: 0))),
          LineSpan(line: 1),
        ]))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false), rows: SurfaceRows())

    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(
        width: 52, color: yellow, hitWidth: 52,
        highlight: StackLayout.DividerHighlight(color: red, width: 1), style: .gutter))
    let view = setup.stack.place.view
    let trailingPt = CGPoint(x: pairSize.width + 38, y: left.surface.config.lineHeight * 0.5)
    setup.window.answersAsKey = false
    setup.window.pointer = NSPoint(x: -100, y: -100)
    let moveEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: view.convert(trailingPt, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: setup.window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    view.mouseMoved(with: moveEvent)
    setup.stack.flush()
    let movedShot = try setup.stack.pixelShot()
    XCTAssertEqual(
      movedShot.rgb(pairSize.width + 30, trailingPt.y), [0, 255, 0],
      "mouseMoved 経由のホバーが非 key 窓の再入で消えずホバー色（緑）で描かれる")

    setup.stack.hover(at: nil)
    left.surface.hover(at: nil)
    setup.stack.flush()
    XCTAssertNil(left.surface.drawn.gutterButtonHover, "前提: 直接経路の前にホバーが未設定")
    setup.stack.hover(at: trailingPt)
    setup.stack.flush()
    let directShot = try setup.stack.pixelShot()
    XCTAssertEqual(directShot.rgb(pairSize.width + 30, trailingPt.y), [0, 255, 0])
    XCTAssertEqual(left.surface.drawn.gutterButtonHover, 100)
  }

  func dispatchMouse(
    view: MetalTextView, window: NSWindow, type: NSEvent.EventType, at point: CGPoint,
    clickCount: Int = 1, flags: NSEvent.ModifierFlags = []
  ) throws {
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: view.convert(point, to: nil), modifierFlags: flags,
        timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1))
    switch type {
    case .leftMouseDown: view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    case .leftMouseUp: view.mouseUp(with: event)
    default: break
    }
  }
}
