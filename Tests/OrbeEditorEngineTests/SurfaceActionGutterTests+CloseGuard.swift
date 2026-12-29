import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceActionGutterTests {
  func testClosingLeftSurfaceDuringPairGutterButtonPressCancelsAndDoesNotFire() throws {
    let pairSize = CGSize(width: 200, height: 180)
    let left = try open("a0\na1\na2\n", name: "a.txt", size: pairSize, placed: false)
    let right = try open("b0\nb1\nb2\n", name: "b.txt", size: pairSize, placed: false)
    let target = ActionGutterRecorder()
    left.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, actionGutter: makeGutter()),
      rows: SurfaceRows(
        spans: [
          LineSpan(line: 0, gutterButtons: GutterButtons(leading: GutterButton(id: 7, style: 0))),
          LineSpan(line: 1),
        ],
        actionGutterTarget: target))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false), rows: SurfaceRows())
    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(width: 52, color: yellow, hitWidth: 52, style: .gutter))
    let btnPt = CGPoint(x: pairSize.width + 14, y: left.surface.config.lineHeight * 0.5)

    try dispatchMouse(
      view: setup.stack.place.view, window: setup.window, type: .leftMouseDown, at: btnPt)
    XCTAssertNotNil(setup.stack.press, "前提: 並列中央ボタン押下中")
    left.surface.close()
    XCTAssertNil(setup.stack.press, "close() で並列中央の押下が解除される")
    try dispatchMouse(
      view: setup.stack.place.view, window: setup.window, type: .leftMouseUp, at: btnPt)
    XCTAssertTrue(target.pressed.isEmpty, "閉じた面へボタン押下が誤発火しない")
  }

  func testClosingOrUnmountingLeftSurfaceDuringPairFoldPressCancelsAndDoesNotFire() throws {
    let pairSize = CGSize(width: 200, height: 180)
    let text = (0..<10).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let foldBand = FoldBand(
      height: 22, background: blue, hoverBackground: green, lineColor: yellow, lineWidth: 1,
      label: nil)
    let divider = StackLayout.Divider(width: 52, color: yellow, hitWidth: 52, style: .gutter)

    let left1 = try open(text, name: "a1.txt", size: pairSize, placed: false)
    let right1 = try open(text, name: "b1.txt", size: pairSize, placed: false)
    let foldTarget1 = FoldRecorder()
    left1.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [2..<6], foldTarget: foldTarget1))
    right1.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [2..<6]))
    let setup1 = makePairStack(
      left: left1.surface, right: right1.surface, pairSize: pairSize, divider: divider)
    let foldPt1 = CGPoint(
      x: pairSize.width + 26, y: CGFloat(left1.surface.rows.top(ofBand: 0)) + 11)
    try dispatchMouse(
      view: setup1.stack.place.view, window: setup1.window, type: .leftMouseDown, at: foldPt1)
    XCTAssertNotNil(setup1.stack.press)
    left1.surface.close()
    XCTAssertNil(setup1.stack.press)
    try dispatchMouse(
      view: setup1.stack.place.view, window: setup1.window, type: .leftMouseUp, at: foldPt1)
    XCTAssertTrue(foldTarget1.pressed.isEmpty)

    let left2 = try open(text, name: "a2.txt", size: pairSize, placed: false)
    let right2 = try open(text, name: "b2.txt", size: pairSize, placed: false)
    let foldTarget2 = FoldRecorder()
    left2.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [2..<6], foldTarget: foldTarget2))
    right2.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [2..<6]))
    let setup2 = makePairStack(
      left: left2.surface, right: right2.surface, pairSize: pairSize, divider: divider)
    let foldPt2 = CGPoint(
      x: pairSize.width + 26, y: CGFloat(left2.surface.rows.top(ofBand: 0)) + 11)
    try dispatchMouse(
      view: setup2.stack.place.view, window: setup2.window, type: .leftMouseDown, at: foldPt2)
    XCTAssertNotNil(setup2.stack.press)
    setup2.stack.setSections([], layout: StackLayout())
    XCTAssertNil(setup2.stack.press, "アンマウントで並列中央の押下参照が即解放される")
    try dispatchMouse(
      view: setup2.stack.place.view, window: setup2.window, type: .leftMouseUp, at: foldPt2)
    XCTAssertTrue(foldTarget2.pressed.isEmpty)
  }
}
