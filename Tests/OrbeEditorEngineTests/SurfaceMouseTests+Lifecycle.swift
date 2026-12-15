import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面のアンマウント・`close()`・別スタック移籍時に、`OverviewPointer` ドラッグ解除漏れや
/// 旧スタックからの越境 `input`／`flush`・オートスクロール継続が起きないことを検証する。
extension SurfaceMouseTests {
  /// `DocumentStack` の縦スクロールバードラッグ中に面をアンマウントして再マウントしても、
  /// 残留した `overview.drag` に次回本文ドラッグが乗っ取られないこと。
  func testUnmountingDuringOverviewDragCancelsDragBeforeRemount() throws {
    let text = (0..<400).map { "row \($0)" }.joined(separator: "\n") + "\n"
    let size = CGSize(width: 600, height: 400)
    let opened = try open(text, size: size)
    let window = host(opened, size: size)
    let view = opened.surface.placed.view
    let bar = opened.surface.surfaceLayout.verticalScrollbar

    // 縦スクロールバーをドラッグ開始し、mouseUp せずにアンマウントする。
    try mouse(opened, .leftMouseDown, at: CGPoint(x: bar.midX, y: 200))
    XCTAssertEqual(opened.surface.drawn.overview.drag, .vertical, "前提: 俯瞰ドラッグ中")
    opened.stack.setSections([], layout: StackLayout())
    XCTAssertNil(view.pointer.surface, "アンマウントで pointer.surface がクリアされる")

    // 再マウント後に本文をドラッグすると、俯瞰ドラッグに乗っ取られず本文選択が動く。
    opened.stack.setSections(
      [StackSection(id: 0, body: .surface(opened.surface))], layout: StackLayout())
    opened.stack.flush()
    let scrolledBefore = opened.surface.scrollPosition.y
    let start = point(opened, row: 1, column: 0)
    let end = point(opened, row: 1, column: 4)
    view.mouseDown(
      with: try makeMouseEvent(in: view, window: window, type: .leftMouseDown, at: start))
    view.mouseDragged(
      with: try makeMouseEvent(in: view, window: window, type: .leftMouseDragged, at: end))
    view.mouseUp(with: try makeMouseEvent(in: view, window: window, type: .leftMouseUp, at: end))

    XCTAssertEqual(opened.surface.scrollPosition.y, scrolledBefore, accuracy: 0.001)
    XCTAssertEqual(opened.surface.selectedRange.length, 4, "本文ドラッグが正常に選択を作る")
    XCTAssertNil(opened.surface.drawn.overview.drag)
  }

  /// ドラッグ中に面が別スタックへ移籍した後、旧スタックの view へ届く `mouseDragged`／`mouseUp` および
  /// 旧ポインタの `frame(now:)` が移籍先スタックへ越境して `input`／`flush`・スクロールを起こさないこと。
  func testSurfaceTransferredToAnotherStackDoesNotReceiveCrossStackMouseOrAutoscroll() throws {
    let text = (0..<200).map { "line \($0) body" }.joined(separator: "\n") + "\n"
    let size = CGSize(width: 500, height: 300)
    let opened = try open(text, size: size, placed: false)
    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false), rows: SurfaceRows())
    let stack1 = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let stack2 = MetalSurfaceStack(style: Self.style(), overview: .document)
    for stack in [stack1, stack2] {
      stack.view.appearance = NSAppearance(named: .darkAqua)
      stack.viewStateDidChange(
        size: size, scale: 2, space: FrameMaterial.defaultSpace, visible: false)
    }
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack1.place.view
    addTeardownBlock { @MainActor in window.contentView = nil }

    stack1.setSections(
      [StackSection(id: "a", body: .surface(opened.surface))], layout: StackLayout())
    stack1.flush()
    let view1 = stack1.place.view
    let start = CGPoint(x: opened.surface.surfaceLayout.text.minX + 10, y: 12)
    let outside = CGPoint(x: start.x, y: size.height + 40)
    view1.mouseDown(
      with: try makeMouseEvent(in: view1, window: window, type: .leftMouseDown, at: start))
    view1.mouseDragged(
      with: try makeMouseEvent(in: view1, window: window, type: .leftMouseDragged, at: outside))
    XCTAssertTrue(view1.pointer.isAutoscrolling, "前提: 旧スタックでオートスクロール中")

    // 旧スタックから外して新スタックへ同期移籍させる。
    stack1.setSections([], layout: StackLayout())
    stack2.setSections(
      [StackSection(id: "b", body: .surface(opened.surface))], layout: StackLayout())
    stack2.flush()

    // 旧スタックへ直接残っていた場合を模擬しても、別スタック判定で打ち切られ越境しない。
    view1.pointer.surface = opened.surface
    let revBefore = stack2.place.box.revision
    let scrollBefore = stack2.position
    let selBefore = opened.surface.selectedRange

    view1.pointer.edge = .below(40)
    view1.pointer.view = view1
    view1.pointer.frame(now: 10)
    view1.pointer.frame(now: 10.1)
    XCTAssertFalse(view1.pointer.isAutoscrolling)
    XCTAssertEqual(stack2.position, scrollBefore)

    let afterPt = CGPoint(x: 120, y: 40)
    view1.mouseDragged(
      with: try makeMouseEvent(in: view1, window: window, type: .leftMouseDragged, at: afterPt))
    view1.mouseUp(
      with: try makeMouseEvent(in: view1, window: window, type: .leftMouseUp, at: afterPt))

    XCTAssertNil(view1.pointer.surface)
    XCTAssertEqual(stack2.place.box.revision, revBefore, "別スタックへ越境 flush しない")
    XCTAssertEqual(opened.surface.selectedRange, selBefore, "別スタックの選択を壊さない")
  }

  private func makeMouseEvent(
    in view: NSView, window: NSWindow, type: NSEvent.EventType, at point: CGPoint
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: view.convert(point, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
  }
}
