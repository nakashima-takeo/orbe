import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 変更行番号ドラッグ中のオートスクロール停止と面ライフサイクル（アンマウント・クローズ・解放）の保護を確かめる。
extension SurfaceNumberSelectTests {
  /// 変更行番号ドラッグでオートスクロール中に面がアンマウントされたとき `CADisplayLink` と `numberSelectHeld` が
  /// 確実に解放され、再マウント後にホバーが再び効くこと。
  func testNumberSelectAutoscrollCancelsOnUnmountAndAllowsHoverAfterRemount() throws {
    let env = try makeAutoscrollEnv()
    let (stack, first, second, recorder) = (env.stack, env.first, env.second, env.recorder)
    let view = stack.place.view

    try env.send(.leftMouseDown, at: env.startPt)
    try env.send(.leftMouseDragged, at: env.belowPt)
    XCTAssertTrue(view.pointer.isAutoscrolling, "前提: 下端外ドラッグでオートスクロール開始")
    XCTAssertTrue(first.surface.numberSelectHeld)
    stack.setSections(
      [
        StackSection(id: "s0", body: .space(estimatedHeight: 400)),
        StackSection(id: "s1", body: .surface(second.surface)),
      ], layout: StackLayout())
    XCTAssertFalse(view.pointer.isAutoscrolling, "アンマウントで CADisplayLink が停止")
    XCTAssertFalse(first.surface.numberSelectHeld, "アンマウントで numberSelectHeld が解除")
    XCTAssertNil(first.surface.numberSelectDrag)
    try env.send(.leftMouseUp, at: env.belowPt)
    XCTAssertTrue(recorder.events.isEmpty, "アンマウント後の mouseUp で誤確定しない")

    stack.setSections(
      [StackSection(id: "s0", body: .surface(first.surface))], layout: StackLayout())
    stack.flush()
    first.surface.hover(at: env.startPt)
    XCTAssertEqual(first.surface.drawn.numberSelectHover, .document(0), "再マウント後にホバーが効く")
  }

  /// オートスクロール中の面が `close()` または解放（`pointer.surface == nil`）されたとき、
  /// `CADisplayLink` が確実に停止し誤通知も起きないこと。
  func testNumberSelectAutoscrollCancelsOnCloseAndDealloc() throws {
    let env = try makeAutoscrollEnv()
    let (stack, first, second, recorder) = (env.stack, env.first, env.second, env.recorder)
    let view = stack.place.view

    try env.send(.leftMouseDown, at: env.startPt)
    try env.send(.leftMouseDragged, at: env.belowPt)
    XCTAssertTrue(view.pointer.isAutoscrolling)
    first.surface.close()
    XCTAssertFalse(view.pointer.isAutoscrolling, "close() で CADisplayLink が停止")
    XCTAssertFalse(first.surface.numberSelectHeld, "close() で numberSelectHeld が解除")
    view.pointer.frame(now: CACurrentMediaTime())
    try env.send(.leftMouseUp, at: env.belowPt)
    XCTAssertFalse(view.pointer.isAutoscrolling)
    XCTAssertTrue(recorder.events.isEmpty)

    stack.setSections(
      [StackSection(id: "s1", body: .surface(second.surface))], layout: StackLayout())
    stack.flush()
    try env.send(.leftMouseDown, at: env.startPt)
    try env.send(.leftMouseDragged, at: env.belowPt)
    XCTAssertTrue(view.pointer.isAutoscrolling)
    view.pointer.surface = nil
    view.pointer.frame(now: CACurrentMediaTime())
    XCTAssertFalse(view.pointer.isAutoscrolling, "pointer.surface == nil の frame(now:) で停止")
  }

  @MainActor
  private struct AutoscrollEnv {
    let stack: MetalSurfaceStack
    let window: NSWindow
    let first: Opened
    let second: Opened
    let recorder: NumberSelectRecorder
    let startPt: CGPoint
    let belowPt: CGPoint

    func send(_ type: NSEvent.EventType, at pt: CGPoint) throws {
      let view = stack.place.view
      let ev = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(pt, to: nil), modifierFlags: [],
          timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
          eventNumber: 0, clickCount: 1, pressure: 1))
      switch type {
      case .leftMouseDown: view.mouseDown(with: ev)
      case .leftMouseDragged: view.mouseDragged(with: ev)
      default: view.mouseUp(with: ev)
      }
    }
  }

  private func makeAutoscrollEnv() throws -> AutoscrollEnv {
    let lines = (0..<40).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let first = try open(lines, name: "a.txt", size: size, placed: false)
    let second = try open(lines, name: "b.txt", size: size, placed: false)
    let recorder = NumberSelectRecorder()
    let rows = SurfaceRows(
      spans: [LineSpan(line: 0, style: 0, numberSelectGroup: 1)], numberSelectTarget: recorder)
    first.surface.setPresentation(makePresentation(), rows: rows)
    second.surface.setPresentation(makePresentation(), rows: rows)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack.place.view
    addTeardownBlock { @MainActor in window.contentView = nil }
    stack.viewStateDidChange(
      size: size, scale: 2, space: FrameMaterial.defaultSpace, visible: false)
    stack.setSections(
      [
        StackSection(id: "s0", body: .surface(first.surface)),
        StackSection(id: "s1", body: .surface(second.surface)),
      ], layout: StackLayout())
    stack.flush()
    let numX = first.surface.surfaceLayout.gutter.numbersStart + 10
    let startPt = CGPoint(x: numX, y: first.surface.config.lineHeight * 0.5)
    return AutoscrollEnv(
      stack: stack, window: window, first: first, second: second, recorder: recorder,
      startPt: startPt, belowPt: CGPoint(x: numX, y: size.height + 40))
  }
}
