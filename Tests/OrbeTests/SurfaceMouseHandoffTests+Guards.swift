import AppKit
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `SurfaceView+Mouse` の境界契約——`resolvedMouseMods` / `resolvedLeftMouseRelease` の
/// 3pt 距離判定と生修飾維持 3 経路、実 `SurfaceView` リンクに対する強制外部クリック実配線、
/// 非 `linkAware` 経路の `lastSentMouseMods` 非汚染、`setSurfaceFocus` 差分ゲート（裏タブ非干渉）、
/// 異常離脱後の左押下先行解放、`flagsChanged` のフォーカス遮断、前面ビュー遮蔽時の保護と初回解除、
/// および `mouseExited` の viewport リセットと左押下中保護を守る。
extension SurfaceMouseHandoffTests {
  /// 純関数 `resolvedMouseMods` / `resolvedLeftMouseRelease` と実 `SurfaceView` で、
  /// `mouseUp` 側の 3pt 距離判定および `fireForceExternal == false` 時の生修飾維持 3 経路を守る。
  @MainActor
  func testResolvedMouseModsAndLeftMouseReleasePreserveRawModsAcrossThreePaths() throws {
    let rawCmdOpt = ghostty_input_mods_e(
      rawValue: GHOSTTY_MODS_SUPER.rawValue | GHOSTTY_MODS_ALT.rawValue)

    // 1. resolvedMouseMods: linkAware && !captured のみ ⌘⌥ → ⌘ へ橋渡しし、他は生修飾を維持。
    XCTAssertEqual(
      SurfaceView.resolvedMouseMods(flags: [.command, .option], linkAware: true, captured: false),
      GHOSTTY_MODS_SUPER)
    XCTAssertEqual(
      SurfaceView.resolvedMouseMods(flags: [.command, .option], linkAware: false, captured: false),
      rawCmdOpt, "linkAware == false では生の ⌘⌥ を維持する")
    XCTAssertEqual(
      SurfaceView.resolvedMouseMods(flags: [.command, .option], linkAware: true, captured: true),
      rawCmdOpt, "マウスキャプチャ中は生の ⌘⌥ を維持する")

    // 2. resolvedLeftMouseRelease: 3 経路（ドラッグ後・mouseDragged なし 10pt 離れ・非 ⌘⌥ 押下→⌘⌥ 解放）。
    let origin = NSPoint(x: 100, y: 100)
    let withinBoundary = SurfaceView.resolvedLeftMouseRelease(
      downPoint: origin, currentPoint: NSPoint(x: 103, y: 100), wasForceExternal: true,
      flags: [.command, .option], captured: false)
    XCTAssertTrue(withinBoundary.fireForceExternal, "3pt ちょうどは強制外部クリックを維持")
    XCTAssertEqual(withinBoundary.mods, GHOSTTY_MODS_SUPER)

    let path1PostDrag = SurfaceView.resolvedLeftMouseRelease(
      downPoint: origin, currentPoint: NSPoint(x: 110, y: 100), wasForceExternal: false,
      flags: [.command, .option], captured: false)
    XCTAssertFalse(path1PostDrag.fireForceExternal)
    XCTAssertEqual(path1PostDrag.mods, rawCmdOpt, "経路 1: ドラッグ解除後 mouseUp は生修飾を維持")

    let path2DirectJump = SurfaceView.resolvedLeftMouseRelease(
      downPoint: origin, currentPoint: NSPoint(x: 110, y: 100), wasForceExternal: true,
      flags: [.command, .option], captured: false)
    XCTAssertFalse(path2DirectJump.fireForceExternal, "経路 2: mouseDragged なしの 10pt 離れ mouseUp を解除")
    XCTAssertEqual(path2DirectJump.mods, rawCmdOpt, "経路 2: 3pt 超 mouseUp は生修飾を維持")

    let path3NonCmdOptDown = SurfaceView.resolvedLeftMouseRelease(
      downPoint: origin, currentPoint: origin, wasForceExternal: false,
      flags: [.command, .option], captured: false)
    XCTAssertFalse(path3NonCmdOptDown.fireForceExternal, "経路 3: 非 ⌘⌥ 押下→⌘⌥ 解放は強制外部発火しない")
    XCTAssertEqual(path3NonCmdOptDown.mods, rawCmdOpt, "経路 3: 非 ⌘⌥ 押下→⌘⌥ 解放も生修飾を維持")

    // 3. 実 SurfaceView: 非 linkAware 経路（⌘+右クリック）のキャッシュ非汚染。
    try assertRealSurfaceNonLinkAwareDoesNotPolluteCache()
  }

  /// `setSurfaceFocus` 差分ゲート（裏タブ・非フォーカス端末のホバー非破棄）と、
  /// 異常離脱 4 経路（`viewDidHide`・フォーカス喪失・`mouseMoved`・デタッチ）での左押下張り付き解消を守る。
  @MainActor
  func testFocusDiffGateProtectsBackgroundTabsAndAbnormalExitsClearLeftPress() throws {
    let (window, wc) = try makeController(caseName: "surface-focus-stuck", tabCount: 2)
    window.setContentSize(NSSize(width: 1000, height: 640))
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()

    let tab0 = wc.current.tabs[0]
    let tab1 = wc.current.tabs[1]
    let surface0 = tab0.surface
    let surface1 = tab1.surface
    // tab1 も一度表示して実 surface を生成させたうえで tab0 へ戻し、生きた裏タブ（surfacePtr != nil）にする。
    wc.select(.tab(tab1), inWorkspaceAt: 0)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertNotNil(surface1.surfacePtr, "前提: 裏タブ1 の libghostty surface が生成済み")
    wc.select(.tab(tab0), inWorkspaceAt: 0)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(surface1.window === window, "前提: 裏タブ1 が窓に接続されたまま保持されている")
    XCTAssertTrue(window.makeFirstResponder(surface0))
    let leftPoint = surface0.convert(NSPoint(x: 80, y: surface0.bounds.midY), to: nil)

    // 1. 差分ゲート: 前面タブ0 のキー喪失でタブ0 はクリアされるが、非フォーカス裏タブ1 は非干渉。
    window.pointer = leftPoint
    surface0.flagsChanged(with: try makeFlagsEvent([.command], in: window))
    XCTAssertEqual(surface0.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    surface1.lastSentMouseMods = GHOSTTY_MODS_SUPER
    surface1.hasPointerInViewport = true

    window.isKey = false
    XCTAssertNil(surface0.lastSentMouseMods, "フォーカス喪失した前面タブはホバーキャッシュをクリア")
    XCTAssertEqual(
      surface1.lastSentMouseMods, GHOSTTY_MODS_SUPER, "focused: false→false の裏タブはキャッシュ非干渉")
    XCTAssertTrue(surface1.hasPointerInViewport, "focused: false→false の裏タブは viewport 状態も非干渉")
    window.isKey = true

    // 2. 異常離脱での左押下解放・物理ドラッグ保護・非フォーカス露出端末のホバー解除。
    try assertAbnormalExitsResetLeftMouseDown(surface: surface0, at: leftPoint, in: window, wc: wc)
    try assertPhysicalDragFocusLossAndUnfocusedVisibleHoverClear(
      surface: surface0, at: leftPoint, in: window, wc: wc)
  }

  /// `flagsChanged` の `isKeyWindow && firstResponder === self` 遮断（`SearchBar` 入力中非貫通）と、
  /// 前面ビュー遮蔽時の `mouseMoved` / `mouseEntered` 保護および初回限りホバー解除を守る。
  @MainActor
  func testFlagsChangedFocusGateAndFrontViewPointerProtection() throws {
    let (window, wc) = try makeController(caseName: "surface-flags-front-view")
    window.setContentSize(NSSize(width: 1000, height: 640))
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()

    let surface = try XCTUnwrap(wc.activeTab?.surface)
    XCTAssertTrue(window.makeFirstResponder(surface))
    let leftPoint = surface.convert(NSPoint(x: 80, y: surface.bounds.midY), to: nil)
    let rightPoint = surface.convert(
      NSPoint(x: surface.bounds.maxX - 80, y: surface.bounds.midY), to: nil)
    window.pointer = leftPoint

    // 1. 非キー窓での flagsChanged は遮断される。
    surface.lastSentMouseMods = nil
    window.isKey = false
    surface.flagsChanged(with: try makeFlagsEvent([.command], in: window))
    XCTAssertNil(surface.lastSentMouseMods, "非キー窓の flagsChanged は通さない")
    window.isKey = true

    // 2. SearchBar 入力中は responder chain 経由で SurfaceView.flagsChanged へ届いても遮断される。
    surface.showSearch()
    window.contentView?.layoutSubtreeIfNeeded()
    let bar = try XCTUnwrap(surface.searchBar)
    pumpMain(
      until: { (window.firstResponder as? NSTextView)?.isDescendant(of: bar) == true },
      timeout: 5, "SearchBar 入力欄へ焦点が入る")
    let searchEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
    surface.lastSentMouseMods = nil
    searchEditor.flagsChanged(with: try makeFlagsEvent([.command], in: window))
    XCTAssertNil(surface.lastSentMouseMods, "SearchBar 入力中の flagsChanged が背後端末へ貫通しない")
    bar.onClose?()
    XCTAssertTrue(window.makeFirstResponder(surface))

    // 3. 右シート前面遮蔽時の mouseMoved / mouseEntered 保護と初回限りホバー解除。
    try assertFrontViewPointerProtection(
      surface: surface, leftPoint: leftPoint, rightPoint: rightPoint, in: window, wc: wc)
  }

  @MainActor
  private func assertFrontViewPointerProtection(
    surface: SurfaceView, leftPoint: NSPoint, rightPoint: NSPoint, in window: OrbeWindowFake,
    wc: WindowController
  ) throws {
    wc.setBrowserMode(.sheet, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.contentView?.hitTest(leftPoint) === surface, "前提: 左側は裸の端末領域")
    XCTAssertTrue(window.contentView?.hitTest(rightPoint) !== surface, "前提: 右側は前面右シートに遮蔽")

    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: leftPoint, flags: [.command], in: window))
    XCTAssertTrue(surface.hasPointerInViewport)
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)

    // 前面ビュー上へ移動した初回のみ hasPointerInViewport を落としてホバーキャッシュをクリアする。
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: rightPoint, flags: [.command], in: window))
    XCTAssertFalse(surface.hasPointerInViewport, "前面ビューへ移った初回で viewport 内フラグを落とす")
    XCTAssertNil(surface.lastSentMouseMods, "前面ビューへ移った初回でホバーキャッシュをクリアする")

    // 2 回目以降の遮蔽 mouseMoved は初回済みのため何もしない（毎フレーム mutex 取得しない）。
    surface.lastSentMouseMods = GHOSTTY_MODS_SUPER
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: rightPoint, flags: [], in: window))
    XCTAssertFalse(surface.hasPointerInViewport)
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER, "遮蔽継続中の 2 回目以降は再解除しない")

    // 前面ビュー上の mouseEntered は貫通しない（裸領域の mouseEntered は通過する対）。
    surface.lastSentMouseMods = nil
    surface.mouseEntered(
      with: try makeEnterExitEvent(.mouseEntered, at: rightPoint, flags: [.command], in: window))
    XCTAssertFalse(surface.hasPointerInViewport, "前面ビュー遮蔽時の mouseEntered は貫通しない")
    XCTAssertNil(surface.lastSentMouseMods)

    surface.mouseEntered(
      with: try makeEnterExitEvent(
        .mouseEntered, at: leftPoint, flags: [.command, .option], in: window))
    XCTAssertTrue(surface.hasPointerInViewport, "対の確かめ: 裸領域の mouseEntered は通過する")
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)

    // mouseExited: 非押下時は viewport 内フラグとホバーキャッシュをリセットし、左押下中は負座標送信とキャッシュを抑止保護。
    surface.mouseExited(
      with: try makeEnterExitEvent(.mouseExited, at: leftPoint, flags: [], in: window))
    XCTAssertFalse(surface.hasPointerInViewport, "非押下時 mouseExited で viewport 内フラグをリセットする")
    XCTAssertNil(surface.lastSentMouseMods, "非押下時 mouseExited でホバーキャッシュをクリアする")

    let ptr = try XCTUnwrap(surface.surfacePtr)
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: leftPoint, flags: [.command], in: window))
    XCTAssertTrue(surface.hasPointerInViewport)
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    surface.mouseExited(
      with: try makeEnterExitEvent(.mouseExited, at: leftPoint, flags: [.command], in: window))
    XCTAssertFalse(surface.hasPointerInViewport, "左押下中 mouseExited でも viewport 内フラグは落とす")
    XCTAssertEqual(
      surface.lastSentMouseMods, GHOSTTY_MODS_SUPER, "左押下中 mouseExited は負座標ホバー解除を送らず保護する")
    XCTAssertFalse(ghostty_surface_has_selection(ptr), "左押下中 mouseExited で負座標による強制選択を起こさない")
    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: leftPoint, flags: [.command], in: window))
  }

  private func makeEnterExitEvent(
    _ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: type, location: point, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, trackingNumber: 1, userData: nil))
  }

  // MARK: - 補助

  @MainActor
  private func assertRealSurfaceNonLinkAwareDoesNotPolluteCache() throws {
    let (window, wc) = try makeController(caseName: "surface-mouse-paths")
    window.setContentSize(NSSize(width: 1000, height: 640))
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()
    let surface = try XCTUnwrap(wc.activeTab?.surface)
    XCTAssertTrue(window.makeFirstResponder(surface))
    let start = surface.convert(NSPoint(x: 80, y: surface.bounds.midY), to: nil)

    // 非 linkAware 経路（⌘+右クリック）で lastSentMouseMods を汚染しない（nil へリセット）。
    window.pointer = start
    surface.flagsChanged(with: try makeFlagsEvent([.command], in: window))
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    surface.rightMouseDown(
      with: try makeMouseEvent(.rightMouseDown, at: start, flags: [.command], in: window))
    XCTAssertNil(surface.lastSentMouseMods, "非 linkAware の ⌘+右クリックでキャッシュを汚染しない")
  }

  @MainActor
  private func assertAbnormalExitsResetLeftMouseDown(
    surface: SurfaceView, at point: NSPoint, in window: OrbeWindowFake, wc: WindowController
  ) throws {
    let ptr = try XCTUnwrap(surface.surfacePtr)
    let otherCell = NSPoint(x: point.x + 120, y: point.y + 40)
    let press: () throws -> Void = {
      XCTAssertTrue(window.makeFirstResponder(surface))
      surface.mouseDown(
        with: try self.makeMouseEvent(
          .leftMouseDown, at: point, flags: [.command, .option], in: window))
      XCTAssertTrue(surface.isLeftMouseDown)
      XCTAssertTrue(surface.hasUnreleasedGhosttyLeftPress)
    }

    // 1. viewDidHide 単独で libghostty 左押下まで解放され、再表示後の別セル移動で誤選択しない。
    window.isKey = false
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: point, flags: [.command, .option], in: window))
    surface.isHidden = true
    XCTAssertFalse(surface.isLeftMouseDown)
    XCTAssertFalse(surface.hasUnreleasedGhosttyLeftPress, "viewDidHide で libghostty 左押下を解放する")
    XCTAssertNil(surface.leftMouseDownPoint)
    XCTAssertFalse(surface.leftMouseDownForceExternal)
    XCTAssertNil(surface.lastSentMouseMods)
    XCTAssertFalse(surface.hasPointerInViewport)
    surface.isHidden = false
    window.isKey = true
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: otherCell, flags: [.command], in: window))
    XCTAssertFalse(ghostty_surface_has_selection(ptr), "viewDidHide 異常離脱後の移動で選択が発生しない")

    // 2. フォーカス喪失（非キー窓化）での解放。
    try press()
    window.isKey = false
    XCTAssertFalse(surface.isLeftMouseDown)
    XCTAssertFalse(surface.hasUnreleasedGhosttyLeftPress)
    XCTAssertNil(surface.lastSentMouseMods)
    window.isKey = true
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: otherCell, flags: [.command], in: window))
    XCTAssertFalse(ghostty_surface_has_selection(ptr))

    // 3. mouseMoved 非押下検知（裸端末・前面ビュー移動）での先行解放。
    try press()
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: otherCell, flags: [.command], in: window))
    XCTAssertFalse(surface.isLeftMouseDown)
    XCTAssertFalse(surface.hasUnreleasedGhosttyLeftPress)
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    XCTAssertFalse(ghostty_surface_has_selection(ptr))
    try assertFrontViewMoveReleasesStaleLeftPress(
      surface: surface, press: press, in: window, wc: wc)

    // 4. ウィンドウデタッチ（WS 切替）での解放（非キー押下でも単独で解放される）。
    window.isKey = false
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: point, flags: [.command, .option], in: window))
    wc.switchWorkspace(to: try XCTUnwrap(wc.store.homeIndex))
    XCTAssertNil(surface.window, "前提: WS 切替でデタッチされている")
    XCTAssertFalse(surface.isLeftMouseDown)
    XCTAssertFalse(surface.hasUnreleasedGhosttyLeftPress)
    XCTAssertNil(surface.lastSentMouseMods)
    XCTAssertFalse(surface.hasPointerInViewport)
    wc.switchWorkspace(to: 0)
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: otherCell, flags: [.command], in: window))
    XCTAssertFalse(ghostty_surface_has_selection(ptr))
  }

  @MainActor
  private func assertFrontViewMoveReleasesStaleLeftPress(
    surface: SurfaceView, press: () throws -> Void, in window: OrbeWindowFake, wc: WindowController
  ) throws {
    let ptr = try XCTUnwrap(surface.surfacePtr)
    wc.setBrowserMode(.sheet, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    let frontViewPoint = surface.convert(
      NSPoint(x: surface.bounds.maxX - 80, y: surface.bounds.midY), to: nil)
    try press()
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: frontViewPoint, flags: [.command], in: window))
    XCTAssertFalse(surface.hasUnreleasedGhosttyLeftPress, "前面ビュー移動時も左押下を先行解放する")
    XCTAssertFalse(surface.hasPointerInViewport)
    XCTAssertFalse(ghostty_surface_has_selection(ptr), "前面ビュー移動時の負座標送信で誤選択しない")
    wc.setBrowserMode(.closed, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
  }

  @MainActor
  private func assertPhysicalDragFocusLossAndUnfocusedVisibleHoverClear(
    surface: SurfaceView, at point: NSPoint, in window: OrbeWindowFake, wc: WindowController
  ) throws {
    let ptr = try XCTUnwrap(surface.surfacePtr)
    let otherCell = NSPoint(x: point.x + 120, y: point.y + 40)
    defer { surface.pressedMouseButtons = { NSEvent.pressedMouseButtons } }

    // 1. 物理ドラッグ中の一時フォーカス喪失は未解放フラグを保持し、
    //    物理解放後の mouseEntered・キーボード復帰（setSurfaceFocus / flagsChanged）・mouseExited の各経路で解放する。
    XCTAssertTrue(window.makeFirstResponder(surface))
    surface.pressedMouseButtons = { 1 }
    surface.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: point, flags: [], in: window))
    window.isKey = false
    XCTAssertTrue(surface.hasUnreleasedGhosttyLeftPress, "物理ドラッグ中のフォーカス喪失では未解放フラグを保持")
    XCTAssertTrue(surface.hasPointerInViewport)
    window.isKey = true
    surface.pressedMouseButtons = { 0 }
    surface.mouseEntered(
      with: try makeEnterExitEvent(.mouseEntered, at: otherCell, flags: [.command], in: window))
    XCTAssertFalse(surface.hasUnreleasedGhosttyLeftPress, "物理解放後の mouseEntered で libghostty 左押下を解放")
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    XCTAssertFalse(ghostty_surface_has_selection(ptr))

    // 1-b. 他アプリ上で物理解放した後にキーボードで窓復帰（setSurfaceFocus(true)）すると即解放され、静止 flagsChanged が効く。
    surface.pressedMouseButtons = { 1 }
    surface.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: point, flags: [], in: window))
    window.isKey = false
    XCTAssertTrue(surface.hasUnreleasedGhosttyLeftPress)
    XCTAssertFalse(surface.isLeftMouseDown)
    surface.pressedMouseButtons = { 0 }
    window.isKey = true
    XCTAssertFalse(
      surface.hasUnreleasedGhosttyLeftPress, "物理解放後のキーボード復帰（setSurfaceFocus(true)）で左押下を解放")
    window.pointer = otherCell
    surface.flagsChanged(with: try makeFlagsEvent([.command, .option], in: window))
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    XCTAssertFalse(ghostty_surface_has_selection(ptr))

    // 1-c. 窓復帰後に物理解放された状態で静止 flagsChanged が届いた経路でも左押下を解放しホバー再評価を通す。
    surface.pressedMouseButtons = { 1 }
    surface.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: point, flags: [], in: window))
    window.isKey = false
    window.isKey = true
    XCTAssertTrue(surface.hasUnreleasedGhosttyLeftPress, "復帰時に物理押下中ならまだ留保する")
    surface.pressedMouseButtons = { 0 }
    window.pointer = otherCell
    surface.flagsChanged(with: try makeFlagsEvent([.command], in: window))
    XCTAssertFalse(surface.hasUnreleasedGhosttyLeftPress, "物理解放後の flagsChanged で左押下を解放")
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    XCTAssertFalse(ghostty_surface_has_selection(ptr))

    // 1-d. 物理解放後に mouseExited が発火した経路でも左押下を解放しホバーキャッシュをクリアする。
    surface.pressedMouseButtons = { 1 }
    surface.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: point, flags: [], in: window))
    window.isKey = false
    window.isKey = true
    surface.lastSentMouseMods = GHOSTTY_MODS_SUPER
    surface.pressedMouseButtons = { 0 }
    surface.mouseExited(
      with: try makeEnterExitEvent(.mouseExited, at: point, flags: [], in: window))
    XCTAssertFalse(surface.hasUnreleasedGhosttyLeftPress, "物理解放後の mouseExited で左押下を解放")
    XCTAssertFalse(surface.hasPointerInViewport)
    XCTAssertNil(surface.lastSentMouseMods, "解放後の mouseExited で負座標送信・キャッシュクリアまで進む")
    XCTAssertFalse(ghostty_surface_has_selection(ptr))

    // 2. 非フォーカス露出端末（右シート焦点中）のリンクホバーが非キー化・viewDidHide・デタッチで解除される。
    wc.setBrowserMode(.sheet, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.makeFirstResponder(wc.browserView))
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: point, flags: [.command], in: window))
    XCTAssertTrue(surface.hasPointerInViewport)
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)

    window.isKey = false
    XCTAssertFalse(surface.hasPointerInViewport, "非フォーカス露出端末も非キー窓化でホバー解除する")
    XCTAssertNil(surface.lastSentMouseMods)
    window.isKey = true

    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: point, flags: [.command], in: window))
    XCTAssertTrue(surface.hasPointerInViewport)
    surface.isHidden = true
    XCTAssertFalse(surface.hasPointerInViewport, "非フォーカス露出端末も viewDidHide でホバー解除する")
    XCTAssertNil(surface.lastSentMouseMods)
    surface.isHidden = false

    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: point, flags: [.command], in: window))
    XCTAssertTrue(surface.hasPointerInViewport)
    wc.switchWorkspace(to: try XCTUnwrap(wc.store.homeIndex))
    XCTAssertFalse(surface.hasPointerInViewport, "非フォーカス露出端末もデタッチでホバー解除する")
    XCTAssertNil(surface.lastSentMouseMods)
  }
}
