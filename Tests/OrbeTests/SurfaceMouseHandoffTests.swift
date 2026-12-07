import AppKit
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 非マウスキャプチャ時の `SurfaceView+Mouse` 状態機械（押下中保護・3pt 手ブレ境界・前面ビュー `hitTest` 遮断・
/// `sendKeyInput` / フォーカス喪失時の `lastSentMouseMods` リセット）および
/// `Ghostty.handleAction(OPEN_URL)` ↔ `WindowController.openTerminalWebURL` の実配線を守る。
final class SurfaceMouseHandoffTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
  }

  /// 非マウスキャプチャ時: 前面ビュー覆い時は `flagsChanged` が貫通せず、裸の端末上では更新され、
  /// キー入力・フォーカス喪失で `lastSentMouseMods` がリセットされ、左押下中は 3pt 境界で
  /// `leftMouseDownForceExternal` の維持と解除が正しく切り替わる。
  @MainActor
  func testNonCapturedMouseStateMachineFlagsChangedHitTestAndModReset() throws {
    let (window, wc) = try makeController(caseName: "surface-mouse-state")
    window.setContentSize(NSSize(width: 1000, height: 640))
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()

    let surface = try XCTUnwrap(wc.activeTab?.surface)
    let ptr = try XCTUnwrap(surface.surfacePtr)
    XCTAssertFalse(ghostty_surface_mouse_captured(ptr), "前提: 通常端末は非マウスキャプチャ")
    XCTAssertTrue(window.makeFirstResponder(surface))

    let leftPoint = surface.convert(NSPoint(x: 80, y: surface.bounds.midY), to: nil)
    let rightPoint = surface.convert(
      NSPoint(x: surface.bounds.maxX - 80, y: surface.bounds.midY), to: nil)

    // 1. 裸の端末上で flagsChanged(.command / [.command, .option]) が lastSentMouseMods を更新する。
    window.pointer = leftPoint
    surface.flagsChanged(with: try makeFlagsEvent([.command], in: window))
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    surface.flagsChanged(with: try makeFlagsEvent([.command, .option], in: window))
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER, "非キャプチャ ⌘⌥ は .option を橋渡し")

    // 2. 右シートを展開し、覆われた右側座標での flagsChanged は hitTest により貫通遮断される。
    wc.setBrowserMode(.sheet, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.makeFirstResponder(surface))
    surface.lastSentMouseMods = GHOSTTY_MODS_SUPER
    window.pointer = rightPoint
    surface.flagsChanged(with: try makeFlagsEvent([], in: window))
    XCTAssertEqual(
      surface.lastSentMouseMods, GHOSTTY_MODS_SUPER, "前面右シート越しの flagsChanged は貫通しない")
    wc.setBrowserMode(.closed, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()

    // 3. キー入力およびフォーカス喪失で lastSentMouseMods が nil にリセットされる。
    surface.lastSentMouseMods = GHOSTTY_MODS_SUPER
    PhysicalKey.a.type(into: surface)
    XCTAssertNil(surface.lastSentMouseMods, "sendKeyInput 後は lastSentMouseMods をリセットする")

    window.pointer = leftPoint
    surface.flagsChanged(with: try makeFlagsEvent([.command], in: window))
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)
    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertNil(surface.lastSentMouseMods, "フォーカス喪失で lastSentMouseMods をリセットする")

    // 4. 左押下状態機械（3pt 以内手ブレ維持・3pt 超で矩形選択へ解放・押下中 flagsChanged 無視・mouseUp 解放）。
    try assertLeftMouseDownForceExternalLifecycle(surface: surface, at: leftPoint, in: window)
  }

  @MainActor
  private func assertLeftMouseDownForceExternalLifecycle(
    surface: SurfaceView, at startWinPoint: NSPoint, in window: OrbeWindowFake
  ) throws {
    XCTAssertTrue(window.makeFirstResponder(surface))
    let down = try makeMouseEvent(
      .leftMouseDown, at: startWinPoint, flags: [.command, .option], in: window)
    surface.mouseDown(with: down)
    XCTAssertTrue(surface.isLeftMouseDown)
    XCTAssertTrue(surface.leftMouseDownForceExternal)
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER)

    // 押下中の flagsChanged は無視され lastSentMouseMods を変えず左押下も誤解放しない。
    window.pointer = startWinPoint
    surface.flagsChanged(with: try makeFlagsEvent([], in: window))
    XCTAssertEqual(surface.lastSentMouseMods, GHOSTTY_MODS_SUPER, "左押下中の flagsChanged は無視する")
    XCTAssertTrue(
      surface.hasUnreleasedGhosttyLeftPress, "アクティブ左押下中の flagsChanged で libghostty 左押下を誤解放しない")

    // 2pt の微小手ブレでは leftMouseDownForceExternal を維持しつつ、押下中移動はキャッシュをクリアする。
    let jitterPoint = NSPoint(x: startWinPoint.x + 2, y: startWinPoint.y)
    surface.mouseDragged(
      with: try makeMouseEvent(
        .leftMouseDragged, at: jitterPoint, flags: [.command, .option], in: window))
    XCTAssertTrue(surface.leftMouseDownForceExternal, "3pt 以内の手ブレは強制外部クリック候補を維持")
    XCTAssertNil(surface.lastSentMouseMods, "押下中移動は次回の静止ホバー再評価のためキャッシュをクリアする")

    // 10pt ドラッグすると強制外部クリック候補を解除する（キャッシュも nil）。
    let dragPoint = NSPoint(x: startWinPoint.x + 10, y: startWinPoint.y)
    surface.mouseDragged(
      with: try makeMouseEvent(
        .leftMouseDragged, at: dragPoint, flags: [.command, .option], in: window))
    XCTAssertFalse(surface.leftMouseDownForceExternal, "3pt 超ドラッグで強制外部クリック候補を解除")
    XCTAssertNil(surface.lastSentMouseMods)

    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: dragPoint, flags: [.command, .option], in: window))
    XCTAssertFalse(surface.isLeftMouseDown)
    XCTAssertNil(surface.leftMouseDownPoint)
    XCTAssertFalse(surface.leftMouseDownForceExternal)
    XCTAssertFalse(surface.isHandlingForceExternalClick)
    XCTAssertNil(surface.lastSentMouseMods)
  }

  /// `Ghostty.handleAction(OPEN_URL)` が通常の正規表現 URL・`isHandlingForceExternalClick` 同期キャプチャ後の
  /// 強制外部起動・OSC 8 信頼 URL の 3 経路を `WindowController.openTerminalWebURL` へ橋渡しする。
  @MainActor
  func testHandleOpenURLRoutesNormalForceExternalAndOSC8AllowToWindowController() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/normal": "<!doctype html><title>Normal</title><p>ok</p>",
      "/osc8": "<!doctype html><title>OSC8</title><p>ok</p>",
    ])
    defer { server.stop() }

    let (window, wc) = try makeController(caseName: "open-url-e2e")
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()
    let surface = try XCTUnwrap(wc.activeTab?.surface)
    let surfacePtr = try XCTUnwrap(surface.surfacePtr)
    let fake = try XCTUnwrap(wc.browserSession.services as? BrowserToolsServicesFake)

    // 1. 強制外部起動（mouseUp の defer と同じく handleAction 直後にフラグを戻しても同期キャプチャで直送される）。
    let forcedURL = server.url(for: "/normal")
    surface.isHandlingForceExternalClick = true
    XCTAssertTrue(
      dispatchOpenURL(
        forcedURL.absoluteString, kind: GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN, surface: surfacePtr))
    surface.isHandlingForceExternalClick = false
    pumpMain(until: { fake.openedExternalURLs == [forcedURL] }, timeout: 5, "強制外部起動が外部ブラウザ窓口へ届く")
    XCTAssertEqual(wc.browserMode, .closed, "強制外部起動では右シートを開かない")

    // 2. 通常クリック → 内蔵ブラウザ右シートが開き、対象ページが読み込まれる。
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    XCTAssertTrue(
      dispatchOpenURL(
        forcedURL.absoluteString, kind: GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN, surface: surfacePtr))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "通常 OPEN_URL で内蔵ブラウザ読込完了")
    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertEqual(wc.browserSession.store.activeTab?.url, forcedURL)

    // 3. OSC 8 信頼 URL（.allow）も openWebURL 経路を通って内蔵ブラウザで開く。
    let osc8URL = server.url(for: "/osc8")
    XCTAssertTrue(
      dispatchOpenURL(
        osc8URL.absoluteString, kind: GHOSTTY_ACTION_OPEN_URL_KIND_OSC8, surface: surfacePtr))
    pumpMain(until: { finishes >= 2 }, timeout: 5, "OSC 8 信頼 URL で内蔵ブラウザ読込完了")
    XCTAssertEqual(wc.browserSession.store.activeTab?.url, osc8URL)
    XCTAssertEqual(fake.openedExternalURLs, [forcedURL], "通常・OSC 8 信頼 URL は外部へ漏らさない")

    // 4. 不可視文字（Bidi 制御文字）入り OSC 8 HTTP URL は UntrustedLink 判定で警告シートを出し遷移・外部起動しない。
    let spoofedOSC8 = "http://127.0.0.1:\(server.port)/\u{202E}evil"
    XCTAssertTrue(
      dispatchOpenURL(spoofedOSC8, kind: GHOSTTY_ACTION_OPEN_URL_KIND_OSC8, surface: surfacePtr))
    pumpMain(until: { window.attachedSheet != nil }, timeout: 5, "不可視文字入り OSC 8 URL で警告シートを提示する")
    let sheet = try XCTUnwrap(window.attachedSheet)
    XCTAssertEqual(wc.browserSession.store.activeTab?.url, osc8URL, "警告対象 OSC 8 で内蔵ブラウザ遷移しない")
    XCTAssertEqual(fake.openedExternalURLs, [forcedURL], "警告対象 OSC 8 で外部ブラウザを起動しない")
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    XCTAssertNil(window.attachedSheet)
  }

  private func dispatchOpenURL(
    _ raw: String, kind: ghostty_action_open_url_kind_e, surface: ghostty_surface_t
  ) -> Bool {
    raw.withCString { ptr in
      var target = ghostty_target_s()
      target.tag = GHOSTTY_TARGET_SURFACE
      target.target.surface = surface
      var action = ghostty_action_s()
      action.tag = GHOSTTY_ACTION_OPEN_URL
      action.action.open_url = ghostty_action_open_url_s(
        kind: kind, url: ptr, len: UInt(raw.utf8.count))
      return Ghostty.shared.handleAction(nil, target, action)
    }
  }

  @MainActor
  func makeController(caseName: String, tabCount: Int = 1) throws -> (
    OrbeWindowFake, WindowController
  ) {
    let dir = TestScratch.caseDir.appendingPathComponent(caseName, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let tabs = (0..<max(1, tabCount)).map { _ in
      TabState(cwd: dir.path, agent: nil, explicitTitle: nil)
    }
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: dir.path, activeTab: 0, tabs: tabs)
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true
    for tab in wc.current.tabs {
      tab.surface!.pressedMouseButtons = { 0 }
    }
    addTeardownBlock { MainActor.assumeIsolated { wc.stopBrowserSession() } }
    return (window, wc)
  }

  func makeFlagsEvent(
    _ flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58))
  }

  func makeMouseEvent(
    _ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
  }

  @MainActor
  func assertDeferredLeftPressRecoveryPaths(
    surface: SurfaceView, ptr: ghostty_surface_t, at point: NSPoint, otherCell: NSPoint,
    in window: OrbeWindowFake
  ) throws {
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

    // 1-c. 窓復帰後に物理押下継続中の flagsChanged / mouseExited では留保を維持し、物理解放後に解放する。
    surface.pressedMouseButtons = { 1 }
    surface.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: point, flags: [], in: window))
    window.isKey = false
    window.isKey = true
    XCTAssertTrue(surface.hasUnreleasedGhosttyLeftPress, "復帰時に物理押下中ならまだ留保する")
    window.pointer = otherCell
    surface.flagsChanged(with: try makeFlagsEvent([.command], in: window))
    XCTAssertTrue(surface.hasUnreleasedGhosttyLeftPress, "物理押下中の flagsChanged では留保を解放しない")
    surface.mouseExited(
      with: try makeEnterExitEvent(.mouseExited, at: point, flags: [], in: window))
    XCTAssertTrue(surface.hasUnreleasedGhosttyLeftPress, "物理押下中の mouseExited では留保を解放しない")
    surface.pressedMouseButtons = { 0 }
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
  }
}
