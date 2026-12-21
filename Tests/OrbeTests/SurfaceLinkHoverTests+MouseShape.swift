import AppKit
import GhosttyKit
import ObjectiveC
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 端末面の `GHOSTTY_ACTION_MOUSE_SHAPE` 正規対応（純マッピング・世代ガード・IO スレッド由来受理・
/// 非キー窓拒否・合成 `.cursorUpdate` 非ちらつき・前面ビュー非侵食・`clearHoveredLink` での非リンク形状復帰・
/// `GroupFacesView.add` → `show` 後の `SurfaceView` トラッキングエリア更新）を守る。
extension SurfaceLinkHoverTests {
  /// `TerminalMouseCursor.cursor(for:)` が公開 AppKit カーソルへ正しく写像し、未対応形状は `.arrow` へフォールバックする。
  func testTerminalMouseCursorMappingCoversAllPublicAppKitShapes() {
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_DEFAULT) === NSCursor.arrow)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU) === NSCursor.contextualMenu)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_POINTER) === NSCursor.pointingHand)
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_CELL) === NSCursor.crosshair)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_CROSSHAIR) === NSCursor.crosshair)
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_TEXT) === NSCursor.iBeam)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT)
        === NSCursor.iBeamCursorForVerticalLayout)
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_ALIAS) === NSCursor.dragLink)
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_COPY) === NSCursor.dragCopy)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_NO_DROP) === NSCursor.operationNotAllowed)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED)
        === NSCursor.operationNotAllowed)
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_GRAB) === NSCursor.openHand)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_GRABBING) === NSCursor.closedHand)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_COL_RESIZE) === NSCursor.columnResize)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_ROW_RESIZE) === NSCursor.rowResize)
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_ZOOM_IN) === NSCursor.zoomIn)
    XCTAssertTrue(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_ZOOM_OUT) === NSCursor.zoomOut)
    XCTAssertEqual(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_N_RESIZE),
      NSCursor.frameResize(position: .top, directions: .outward))
    XCTAssertEqual(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_EW_RESIZE),
      NSCursor.frameResize(position: .left, directions: .all))
    XCTAssertEqual(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_NESW_RESIZE),
      NSCursor.frameResize(position: .topRight, directions: .all))
    XCTAssertEqual(
      TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_NWSE_RESIZE),
      NSCursor.frameResize(position: .topLeft, directions: .all))
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_HELP) === NSCursor.arrow)
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_WAIT) === NSCursor.arrow)
    XCTAssertTrue(TerminalMouseCursor.cursor(for: GHOSTTY_MOUSE_SHAPE_MOVE) === NSCursor.arrow)
  }

  /// `MOUSE_SHAPE` の世代ガード・IO スレッド由来（`generation == nil`）受理・非キー窓 `POINTER` 拒否・
  /// 合成 `.cursorUpdate` 非ちらつき・前面ビュー非侵食・`clearHoveredLink` での非リンク形状復帰を守る。
  func testMouseShapeGuardsGenerationNonKeySyntheticCursorUpdateAndForegroundViews() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center

    // 1. 通常の POINTER 通知で指カーソルへ切り替わり、合成 .cursorUpdate でもちらつかない。
    NSCursor.arrow.set()
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_POINTER)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    let syntheticCursor = try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .cursorUpdate, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "合成 .cursorUpdate でも指カーソルを維持する")

    // 2. clearHoveredLink で直前の非リンク形状（TEXT → I ビーム）へ即復帰する。
    surface.clearHoveredLink()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_TEXT)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam)

    // 3. 世代ガード: main スレッド由来の遅延 POINTER は clearHoveredLink 後に破棄される。
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    surface.clearHoveredLink()
    nextTurn()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_TEXT, "クリア前の遅延 POINTER は破棄される")
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam)

    // 4. IO スレッド由来（generation == nil）の TUI 形状切替は clearHoveredLink 後も受理され、
    //    その後の POINTER → clearHoveredLink で TUI の DEFAULT（矢印）へ戻る。
    try verifyBackgroundThreadTuiShapeAndNonKeyGuard(fx: fx, syntheticCursor: syntheticCursor)

    // 5. 前面ビュー非侵食（!ownsPointer）と窓内・窓外での clearHoveredLink 挙動。
    try verifyForegroundViewNonClobbering(fx: fx, center: center, syntheticCursor: syntheticCursor)
  }

  /// `GroupFacesView.add`（非表示追加）→ 非 key 窓でのトラッキングエリア更新 → `GroupFacesView.show`
  /// （可視化）の経路で、2 枚目タブの `SurfaceView` にも 2 本の `NSTrackingArea`（`.mouseMoved` 系＋
  /// `.cursorUpdate` 系）が確実に張られ、`cursorUpdate` が機能する。
  func testGroupFacesAddThenShowInstallsSurfaceTrackingAreasAndCursorUpdate() throws {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isKey = false
    holdUntilTestEnds(window)

    let faces = GroupFacesView(editor: EditorPaneView(root: TestScratch.caseDir.path))
    faces.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
    window.contentView = faces
    placeOffscreen(window)

    let tab1 = SurfaceScrollView(
      surfaceView: SurfaceView(frame: faces.bounds, cwd: TestScratch.caseDir.path))
    let tab2 = SurfaceScrollView(
      surfaceView: SurfaceView(frame: faces.bounds, cwd: TestScratch.caseDir.path))
    faces.add(face: .terminal(tab1))
    faces.show(face: .terminal(tab1))
    faces.add(face: .terminal(tab2))
    flush(window)

    // 非 key 窓で一度 _updateTrackingAreasIfNeeded を走らせる（tab2 はまだ非表示）。
    runTrackingAreaUpdate(in: window)
    XCTAssertEqual(tab1.surfaceView.trackingAreas.count, 2, "可視タブ 1 に 2 本の tracking area が張られる")

    // tab2 へ切り替えて可視化し、再度 _updateTrackingAreasIfNeeded を走らせる。
    faces.show(face: .terminal(tab2))
    flush(window)
    runTrackingAreaUpdate(in: window)
    XCTAssertEqual(
      tab2.surfaceView.trackingAreas.count, 2,
      "非表示追加→可視化後のタブ 2 にも .activeAlways と .cursorUpdate の 2 本が張られる")
    XCTAssertTrue(
      tab2.surfaceView.trackingAreas.contains { $0.options.contains(.cursorUpdate) },
      ".cursorUpdate 用 tracking area が登録される")

    // key 窓にして合成 .cursorUpdate を流すと、tab2 の resolvedCursor（初期 TEXT → I ビーム）が適用される。
    window.isKey = true
    window.pointer = surfacePoint(tab2.surfaceView, x: 200, y: 200)
    NSCursor.arrow.set()
    let syntheticCursor = try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .cursorUpdate, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
    tab2.surfaceView.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam)
  }

  private func verifyBackgroundThreadTuiShapeAndNonKeyGuard(
    fx: TerminalFixture, syntheticCursor: NSEvent
  ) throws {
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)

    let dispatched = expectation(description: "IO スレッド相当の背景スレッドから MOUSE_SHAPE を送出する")
    let rawBits = UInt(bitPattern: ptr)
    DispatchQueue.global(qos: .userInitiated).async {
      if let bgPtr = UnsafeMutableRawPointer(bitPattern: rawBits) {
        _ = Self.dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_DEFAULT, surface: bgPtr)
      }
      dispatched.fulfill()
    }
    wait(for: [dispatched], timeout: 2)
    surface.clearHoveredLink()
    pumpMain(until: { surface.mouseShape == GHOSTTY_MOUSE_SHAPE_DEFAULT }, timeout: 2)
    XCTAssertEqual(surface.nonLinkMouseShape, GHOSTTY_MOUSE_SHAPE_DEFAULT)
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "マウス対応 TUI の DEFAULT で矢印になる")

    // 非キー窓では POINTER を取り込まない。
    window.isKey = false
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_DEFAULT, "非キー窓の POINTER は取り込まない")

    // キー窓復帰後に POINTER → clearHoveredLink で TUI の DEFAULT（矢印）へ戻る。
    window.isKey = true
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    surface.clearHoveredLink()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_DEFAULT, "TUI の非リンク形状 DEFAULT へ戻る")
    XCTAssertTrue(NSCursor.current === NSCursor.arrow)
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.arrow)
  }

  private func verifyForegroundViewNonClobbering(
    fx: TerminalFixture, center: NSPoint, syntheticCursor: NSEvent
  ) throws {
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)

    // 前面ビュー遮蔽中（!ownsPointer）は applyMouseShape(POINTER) を取り込まず、cursorUpdate もカーソルを奪わない。
    let cover = NSView(frame: fx.tab.group.view.bounds)
    fx.tab.group.view.addSubview(cover)
    NSCursor.crosshair.set()
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_DEFAULT, "前面ビュー遮蔽中の POINTER は取り込まない")
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビュー上のカーソルを奪わない")
    surface.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "非所有時の cursorUpdate でカーソルを奪わない")
    cover.removeFromSuperview()

    // 所有中に POINTER を取得した直後に前面ビューへ遮蔽された場合、既に別カーソルなら奪わず、
    // pointingHand 残留時のみ窓内で .arrow へ戻す。
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_POINTER)
    fx.tab.group.view.addSubview(cover)
    NSCursor.crosshair.set()
    surface.clearHoveredLink()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_DEFAULT)
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビューのカーソルを clearHoveredLink で潰さない")
    cover.removeFromSuperview()

    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    fx.tab.group.view.addSubview(cover)
    surface.clearHoveredLink()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_DEFAULT)
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "窓内で指カーソルが残留していれば矢印へ戻す")
    cover.removeFromSuperview()

    // 所有中に POINTER を取得した後にポインタが窓外へ出た場合、clearHoveredLink で他アプリのカーソルを奪わない。
    XCTAssertTrue(dispatchMouseShape(GHOSTTY_MOUSE_SHAPE_POINTER, surface: ptr))
    nextTurn()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    window.pointer = NSPoint(x: -50, y: -50)
    surface.clearHoveredLink()
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_DEFAULT)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "窓外ポインタ時はカーソルを上書きしない")

    window.pointer = center
  }

  private nonisolated static func dispatchMouseShape(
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

  private func dispatchMouseShape(
    _ shape: ghostty_action_mouse_shape_e, surface: ghostty_surface_t
  ) -> Bool {
    Self.dispatchMouseShape(shape, surface: surface)
  }

  private func runTrackingAreaUpdate(in window: NSWindow) {
    guard let ivar = class_getInstanceVariable(NSWindow.self, "_trackingAreaManager"),
      let manager = object_getIvar(window, ivar) as AnyObject?
    else {
      XCTFail("_trackingAreaManager を取得できない")
      return
    }
    _ = manager.perform(NSSelectorFromString("_updateTrackingAreasIfNeeded"))
  }
}
