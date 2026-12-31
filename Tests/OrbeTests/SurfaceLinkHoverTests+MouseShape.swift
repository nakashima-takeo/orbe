import AppKit
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SurfaceLinkHoverTests {
  func testMouseShapeAppliesPointerPreservesSyntheticCursorUpdateAndGuardsGeneration() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    window.pointer = surfacePoint(surface, x: 200, y: 200)
    let syntheticCursor = try makeCursorUpdateEvent(in: window)

    NSCursor.arrow.set()
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "合成 .cursorUpdate でも指カーソルを維持する")

    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam)

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    surface.clearHoveredLink()
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "クリア前の遅延 POINTER は破棄される")
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "遅延 POINTER が内部形状へ残留していない")
  }

  func testMouseShapeAcceptsNonLinkShapeAcrossClearAndRejectsNonKeyOrHiddenPointer() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center
    let syntheticCursor = try makeCursorUpdateEvent(in: window)

    NSCursor.iBeam.set()
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_DEFAULT, surface: ptr))
    surface.clearHoveredLink()
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "非リンク形状は clearHoveredLink で破棄されず矢印になる")

    window.isKey = false
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    window.isKey = true
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "非キー窓の POINTER は取り込まない")

    surface.isHidden = true
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    surface.isHidden = false
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "非表示中の POINTER は取り込まない")

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "TUI の非リンク形状（矢印）へ復帰する")
    NSCursor.iBeam.set()
    surface.mouseEntered(with: try makeMouseEnterEvent(at: center, in: window))
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "mouseEntered で現在の非リンク形状を適用する")
  }

  func testMouseShapeDoesNotClobberForegroundViewsAndResetsResidualPointerOnlyInsideWindow() throws
  {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center
    let syntheticCursor = try makeCursorUpdateEvent(in: window)
    let cover = NSView(frame: fx.controller.faces(of: fx.tab.group).view.bounds)

    fx.controller.faces(of: fx.tab.group).view.addSubview(cover)
    NSCursor.crosshair.set()
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビュー上のカーソルを奪わない")
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "非所有時の cursorUpdate で奪わない")
    NSCursor.pointingHand.set()
    surface.clearHoveredLink()
    XCTAssertTrue(
      NSCursor.current === NSCursor.pointingHand,
      "非所有時の POINTER を取り込まないため前面ビュー自身の指カーソルを潰さない")
    cover.removeFromSuperview()
    surface.mouseEntered(with: try makeMouseEnterEvent(at: center, in: window))
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "遮蔽解除後に非所有 POINTER が残留していない")

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    fx.controller.faces(of: fx.tab.group).view.addSubview(cover)
    NSCursor.crosshair.set()
    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビューが設定済みの別カーソルを潰さない")
    cover.removeFromSuperview()

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    fx.controller.faces(of: fx.tab.group).view.addSubview(cover)
    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "窓内で指カーソルが残留していれば矢印へ戻す")
    cover.removeFromSuperview()

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    window.pointer = NSPoint(x: -50, y: -50)
    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "窓外ポインタ時はカーソルを上書きしない")
    window.pointer = center
    surface.mouseEntered(with: try makeMouseEnterEvent(at: center, in: window))
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "窓内復帰時には非リンク形状へ戻っている")
  }

  func testMouseShapeResetsResidualPointerOnHideAndWindowDetach() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center
    let syntheticCursor = try makeCursorUpdateEvent(in: window)

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    surface.isHidden = true
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "非表示化で窓内の残留指カーソルを矢印へ戻す")
    surface.isHidden = false
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "再表示後は元の非リンク形状へ戻っている")

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    surface.removeFromSuperview()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "窓離脱時に去る端末面の残留指カーソルを矢印へ戻す")
  }

  func testMouseShapeRestoresIBeamOnTabRenameWhilePointerRemainsOnTerminal() throws {
    let fx = try makeTerminalFixture()
    let (window, wc, surface, ptr) = (fx.window, fx.controller, fx.surface, fx.surfacePtr)
    window.pointer = surfacePoint(surface, x: 200, y: 200)

    try showHover("https://example.com/rename", on: surface, ptr: ptr)
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    wc.beginTabRename()
    XCTAssertNil(visibleHoverText(surface), "タブ改名開始でホバープレビューを即消去する")
    XCTAssertTrue(
      NSCursor.current === NSCursor.iBeam,
      "端末面が可視のままのタブ改名開始では矢印ではなく直前の非リンク形状（I ビーム）へ戻る")
    wc.endTabRename()
  }

  private func dispatchMouseShape(
    _ shape: ghostty_action_mouse_shape_e, surface: ghostty_surface_t
  ) -> Bool {
    var target = ghostty_target_s()
    target.tag = GHOSTTY_TARGET_SURFACE
    target.target.surface = surface
    var action = ghostty_action_s()
    action.tag = GHOSTTY_ACTION_MOUSE_SHAPE
    action.action.mouse_shape = shape
    return Ghostty.shared.handleAction(nil, target, action)
  }

  private func makeCursorUpdateEvent(in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .cursorUpdate, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
  }

  private func makeMouseEnterEvent(at point: NSPoint, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .mouseEntered, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1,
        userData: nil))
  }
}
