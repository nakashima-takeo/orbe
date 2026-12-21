import AppKit
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 端末面の `GHOSTTY_ACTION_MOUSE_SHAPE` 制御（リンク指カーソル切替・合成 `.cursorUpdate` 非ちらつき・
/// `POINTER` 限定の世代ガード・割り込みクリアを跨ぐ非リンク形状受理・非キー／非表示／非所有時の `POINTER` 拒否・
/// 前面ビュー非侵食・`clearHoveredLink` での非リンク形状復帰と非表示／窓離脱／窓内残留リセット・窓外非干渉）を守る。
///
/// 壊れると何が起きるか。リンクの `⌘` ホバーで指カーソルにならず解除後に指カーソルが張り付く、
/// マウス対応 TUI の矢印復帰が壊れる、検索バー・前面オーバーレイ・他アプリ上のカーソルを端末が奪う。
extension SurfaceLinkHoverTests {
  /// `POINTER` 通知で指カーソルへ切り替わり、合成 `.cursorUpdate` でもちらつかず、`clearHoveredLink` で
  /// 既定の非リンク形状（I ビーム）へ即復帰し、クリア前に積まれた遅延 `POINTER` は世代不一致で破棄される。
  func testMouseShapeAppliesPointerPreservesSyntheticCursorUpdateAndGuardsGeneration() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    window.pointer = surfacePoint(surface, x: 200, y: 200)
    let syntheticCursor = try makeCursorUpdateEvent(in: window)

    // 1. POINTER 通知で指カーソルへ切り替わり、合成 .cursorUpdate でも維持する。
    NSCursor.arrow.set()
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "合成 .cursorUpdate でも指カーソルを維持する")

    // 2. clearHoveredLink で既定の非リンク形状（TEXT → I ビーム）へ即復帰する。
    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam)

    // 3. 世代ガード: クリア前に積まれた main 由来遅延 POINTER は nextTurn() で破棄される。
    //    対の陽性は手順 1（同じ nextTurn() 時点で pointingHand へ切り替わる）。
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    surface.clearHoveredLink()
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "クリア前の遅延 POINTER は破棄される")
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "遅延 POINTER が内部形状へ残留していない")
  }

  /// `POINTER` 以外の TUI 非リンク形状は main スレッド上の割り込み `clearHoveredLink` を跨いでも受理され、
  /// 非キー窓・非表示時の `POINTER` は取り込まれず、解除時は TUI の非リンク形状（矢印）へ戻る。
  func testMouseShapeAcceptsNonLinkShapeAcrossClearAndRejectsNonKeyOrHiddenPointer() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center
    let syntheticCursor = try makeCursorUpdateEvent(in: window)

    // 1. main スレッド由来の TUI 非リンク形状（DEFAULT）は直後の clearHoveredLink を跨いでも破棄されず受理される。
    NSCursor.iBeam.set()
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_DEFAULT, surface: ptr))
    surface.clearHoveredLink()
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "非リンク形状は clearHoveredLink で破棄されず矢印になる")

    // 2. 非キー窓および非表示中の POINTER は取り込まない（復帰後の cursorUpdate でも矢印を維持）。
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

    // 3. アクティブ・可視時に POINTER → clearHoveredLink で TUI の矢印へ戻り、mouseEntered でも維持する。
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "TUI の非リンク形状（矢印）へ復帰する")
    NSCursor.iBeam.set()
    surface.mouseEntered(with: try makeMouseEnterEvent(at: center, in: window))
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "mouseEntered で現在の非リンク形状を適用する")
  }

  /// 前面ビュー遮蔽中（`!ownsPointer`）の `POINTER` 通知は取り込まず前面のカーソルを奪わない。
  /// 所有中に得た `POINTER` の解除時のみ、非所有でも窓内に指カーソルが残留していれば矢印へ戻し、窓外には干渉しない。
  func testMouseShapeDoesNotClobberForegroundViewsAndResetsResidualPointerOnlyInsideWindow() throws
  {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center
    let syntheticCursor = try makeCursorUpdateEvent(in: window)
    let cover = NSView(frame: fx.tab.group.view.bounds)

    // 1. 前面ビュー遮蔽中は POINTER を取り込まず、前面カーソル（別形状・指カーソルとも）を奪わない。
    fx.tab.group.view.addSubview(cover)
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

    // 2. 所有中に POINTER を得た直後に前面ビューへ遮蔽された場合: 別カーソルなら奪わず、指カーソル残留時のみ矢印へ戻す。
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    fx.tab.group.view.addSubview(cover)
    NSCursor.crosshair.set()
    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビューが設定済みの別カーソルを潰さない")
    cover.removeFromSuperview()

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    fx.tab.group.view.addSubview(cover)
    surface.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "窓内で指カーソルが残留していれば矢印へ戻す")
    cover.removeFromSuperview()

    // 3. 所有中に POINTER を得た後に窓外へ出た場合、clearHoveredLink は窓外カーソルへ干渉しない。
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

  /// リンクホバーで指カーソルを得た後に端末面が非表示化（`isHidden = true`）または窓から離脱
  /// （`removeFromSuperview()`）しても、窓内に指カーソルを取り残さず矢印へ復帰させる。
  func testMouseShapeResetsResidualPointerOnHideAndWindowDetach() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center
    let syntheticCursor = try makeCursorUpdateEvent(in: window)

    // 1. 非表示化（viewDidHide → clearHoveredLink）で残留指カーソルを矢印へ戻し、再表示時は元の I ビームに戻る。
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    surface.isHidden = true
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "非表示化で窓内の残留指カーソルを矢印へ戻す")
    surface.isHidden = false
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "再表示後は元の非リンク形状へ戻っている")

    // 2. 窓離脱（viewWillMove(toWindow: nil) → clearHoveredLink(detaching: true)）で矢印へ戻す。
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    surface.removeFromSuperview()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "窓離脱時に去る端末面の残留指カーソルを矢印へ戻す")
  }

  /// タブ改名開始（`beginTabRename`）は端末面が可視かつポインタ所有のままのため、
  /// `⌘` ホバープレビューを消去しつつ直前の非リンク形状（`iBeam`）へ戻す。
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
