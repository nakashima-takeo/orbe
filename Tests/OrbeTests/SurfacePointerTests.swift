import AppKit
import Carbon.HIToolbox
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `SurfaceView+Mouse` の前面ビュー遮蔽・ホバー解除・静止 `⌘+左クリック` のリンク再評価と、
/// `SurfaceView+Keyboard` の `flagsChanged` による修飾通知・前面ビューホバー解除を、実 libghostty + PTY で守る。
///
/// 壊れると何が起きるか。`⌥` 透かし中や検索バー・前面オーバーレイに覆われた領域上で背面端末へ
/// マウス移動レポートが貫通しホバーが張り付く一方、リンク上で静止したまま `⌘クリック` しても反応しない。
final class SurfacePointerTests: OrbeTestCase {
  /// 前面ビュー（`⌥` 透かしの器）に覆われた座標での `mouseEntered` / `mouseMoved` は libghostty へ
  /// 送出されず、露出している座標では SGR マウス移動レポートが届く（対の確認）。
  @MainActor
  func testPointerEnterAndMoveAreBlockedWhenCoveredByAFrontView() throws {
    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 800, height: 500))
    let dump = try dump(.mouseReport, window: window)
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()

    let surface = try XCTUnwrap(dump.tab.surface)
    let ptr = try XCTUnwrap(surface.surfacePtr)
    XCTAssertTrue(ghostty_surface_mouse_captured(ptr), "前提: 端末アプリがマウス移動レポートを有効化している")

    let p1 = surface.convert(NSPoint(x: 120, y: surface.bounds.midY), to: nil)
    let p2 = surface.convert(NSPoint(x: 240, y: surface.bounds.midY), to: nil)
    let p3 = surface.convert(NSPoint(x: 360, y: surface.bounds.midY), to: nil)
    XCTAssertTrue(window.contentView?.hitTest(p1) === surface, "前提: 露出領域は端末がポインタを持つ")

    // 1. 対の肯定（露出時）: mouseEntered / mouseMoved が SGR マウス移動レポートとして PTY へ届く。
    surface.mouseEntered(with: try makeEnterEvent(at: p1, in: window))
    assertSGRMouseMove(try XCTUnwrap(dump.next()), label: "露出時の mouseEntered")
    surface.mouseMoved(with: try makeMoveEvent(at: p2, in: window))
    assertSGRMouseMove(try XCTUnwrap(dump.next()), label: "露出時の mouseMoved")

    // 2. 否定（前面ビュー遮蔽時）: ⌥ 透かし中は端末が見えていても前面の器が hitTest を遮り、
    //    直前と別セルの p3 への mouseMoved を含めマウスレポートを送出しない。
    dump.controller.toggleEditorFace()
    dump.tab.group.view.show(.peek, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertFalse(dump.tab.terminal!.isHiddenOrHasHiddenAncestor, "前提: 透かし中は端末が見える")
    XCTAssertTrue(window.contentView?.hitTest(p1) !== surface, "前提: 透かし中は前面の器がポインタを遮る")
    XCTAssertTrue(window.contentView?.hitTest(p3) !== surface, "前提: 透かし中は p3 も前面の器が遮る")

    surface.mouseEntered(with: try makeEnterEvent(at: p1, in: window))
    surface.mouseMoved(with: try makeMoveEvent(at: p3, in: window))
    PhysicalKey.a.type(into: surface)
    XCTAssertEqual(
      dump.next(), TtyDumpTab.hex("a"),
      "前面ビュー遮蔽中の mouseEntered / mouseMoved はマウスレポートを送出しない")

    // 3. 遮蔽解除後は再び露出領域の mouseMoved が届く。
    dump.tab.group.view.show(.tab, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.contentView?.hitTest(p1) === surface, "前提: 遮蔽解除後は端末がポインタを持つ")
    surface.mouseMoved(with: try makeMoveEvent(at: p1, in: window))
    assertSGRMouseMove(try XCTUnwrap(dump.next()), label: "遮蔽解除後の mouseMoved")
  }

  /// 変換中・非キー窓・非 firstResponder 中の `flagsChanged` は送出されず、露出リンク上で条件を満たす
  /// 静止 `flagsChanged(.command)` はホバーを成立させる。非 firstResponder でも露出リンク上の静止
  /// `⌘+左クリック` は押下時にリンクを再評価して `OPEN_URL` を発火する。
  @MainActor
  func testStaticCommandClickOpensLinkAndGuardsFlagsChanged() throws {
    let fixture = try makeLinkSurface()
    let (window, surface) = (fixture.window, fixture.surface)
    let ptr = try XCTUnwrap(surface.surfacePtr)
    let cmdDown = try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [.command], in: window)
    let cmdUp = try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [], in: window)

    // 1. 変換中・非キー窓・非 firstResponder では flagsChanged を送らず、ホバーが成立しない。
    //    各ケースで異なるセルを使い、連続クリックによるダブルクリック判定を避ける。
    let pComposing = cellCenter(in: surface, col: 0, row: 0)
    window.pointer = pComposing
    surface.mouseMoved(with: try makeMoveEvent(at: pComposing, in: window))
    surface.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    surface.flagsChanged(with: cmdDown)
    surface.unmarkText()
    sendGhosttyCommandClick(ptr)
    nextTurn()
    assertNoSheet(in: window, "変換中の flagsChanged は送出しない")

    let pNonKey = cellCenter(in: surface, col: 2, row: 0)
    window.pointer = pNonKey
    surface.mouseMoved(with: try makeMoveEvent(at: pNonKey, in: window))
    window.isKey = false
    surface.flagsChanged(with: cmdDown)
    window.isKey = true
    sendGhosttyCommandClick(ptr)
    nextTurn()
    assertNoSheet(in: window, "非キー窓の flagsChanged は送出しない")

    let pNonResponder = cellCenter(in: surface, col: 4, row: 0)
    window.pointer = pNonResponder
    surface.mouseMoved(with: try makeMoveEvent(at: pNonResponder, in: window))
    XCTAssertTrue(window.makeFirstResponder(nil))
    surface.flagsChanged(with: cmdDown)
    XCTAssertTrue(window.makeFirstResponder(surface))
    sendGhosttyCommandClick(ptr)
    nextTurn()
    assertNoSheet(in: window, "非 firstResponder の flagsChanged は送出しない")

    // 2. 対の陽性: キー窓・firstResponder・非変換中で静止したまま flagsChanged(.command) でホバーが成立する。
    let pStatic = cellCenter(in: surface, col: 6, row: 0)
    window.pointer = pStatic
    surface.mouseMoved(with: try makeMoveEvent(at: pStatic, in: window))
    surface.flagsChanged(with: cmdDown)
    sendGhosttyCommandClick(ptr)
    nextTurn()
    try assertSheetAndDismiss(in: window, "静止 flagsChanged(.command) で OPEN_URL が発火する")
    surface.flagsChanged(with: cmdUp)

    // 3. 非 firstResponder でも露出リンク上の静止 ⌘+左クリックは押下時にリンクを再評価して起動する。
    let pMouseDown = cellCenter(in: surface, col: 8, row: 0)
    window.pointer = pMouseDown
    XCTAssertTrue(window.makeFirstResponder(nil))
    surface.mouseMoved(with: try makeMoveEvent(at: pMouseDown, in: window))
    surface.flagsChanged(with: cmdDown)
    try sendCommandClick(at: pMouseDown, on: surface, in: window)
    nextTurn()
    try assertSheetAndDismiss(
      in: window, "非 firstResponder でも露出リンク上の静止 ⌘+左クリックで OPEN_URL が発火する")
  }

  /// 前面ビュー上への非押下 `mouseMoved`、および静止ポインタ上へ前面ビューが重なった後の
  /// `flagsChanged(.command)` のいずれでもホバー状態が解除され、背面リンクへ誤ホバー・起動しない。
  @MainActor
  func testFrontViewClearsLinkHoverOnMouseMoveAndFlagsChanged() throws {
    let fixture = try makeLinkSurface()
    let (window, surface) = (fixture.window, fixture.surface)
    let ptr = try XCTUnwrap(surface.surfacePtr)
    let cmdDown = try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [.command], in: window)
    let cmdUp = try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [], in: window)
    let faces = fixture.tab.group.view

    // 1. 露出リンク上で ⌘ ホバーした直後、前面ビュー上へ非押下 mouseMoved するとホバー状態が解除される。
    let pMoved = cellCenter(in: surface, col: 0, row: 0)
    window.pointer = pMoved
    surface.mouseMoved(with: try makeMoveEvent(at: pMoved, flags: [.command], in: window))
    let rightFrontView = NSView(
      frame: NSRect(
        x: faces.bounds.midX, y: 0, width: faces.bounds.width / 2, height: faces.bounds.height))
    faces.addSubview(rightFrontView)
    let coveredPoint = rightFrontView.convert(
      NSPoint(x: rightFrontView.bounds.midX, y: rightFrontView.bounds.midY), to: nil)
    XCTAssertTrue(window.contentView?.hitTest(coveredPoint) === rightFrontView, "前提: 前面ビューが座標を覆う")

    window.pointer = coveredPoint
    surface.mouseMoved(with: try makeMoveEvent(at: coveredPoint, in: window))
    sendGhosttyCommandClick(ptr)
    nextTurn()
    assertNoSheet(in: window, "前面ビュー進入後の非押下 mouseMoved でホバー状態が解除される")
    rightFrontView.removeFromSuperview()

    // 2. 露出リンク上で無修飾 mouseMoved 後、mouseMoved を送らず前面ビューが静止ポインタ上へ重なった状態で
    //    flagsChanged(.command) を送ってもホバーが解除され背面リンクへ誤ホバー・起動しない。
    let pCoveredStatic = cellCenter(in: surface, col: 2, row: 0)
    window.pointer = pCoveredStatic
    XCTAssertTrue(window.contentView?.hitTest(pCoveredStatic) === surface, "前提: 重なる前は端末がポインタを持つ")
    surface.mouseMoved(with: try makeMoveEvent(at: pCoveredStatic, in: window))
    let overlayView = NSView(frame: faces.bounds)
    faces.addSubview(overlayView)
    XCTAssertTrue(
      window.contentView?.hitTest(pCoveredStatic) === overlayView,
      "前提: 静止ポインタ上を前面ビューが覆う")

    surface.flagsChanged(with: cmdDown)
    sendGhosttyCommandClick(ptr)
    nextTurn()
    assertNoSheet(
      in: window, "静止ポインタ上へ前面ビューが重なった後の flagsChanged(.command) で背面リンクへ誤ホバー・起動しない")
    surface.flagsChanged(with: cmdUp)
    overlayView.removeFromSuperview()

    // 3. 対の陽性: 前面ビューが無ければ露出リンク上の静止 flagsChanged(.command) は同じ経路で起動する。
    let pExposed = cellCenter(in: surface, col: 4, row: 0)
    window.pointer = pExposed
    XCTAssertTrue(window.contentView?.hitTest(pExposed) === surface, "前提: 前面ビュー除去後は端末がポインタを持つ")
    surface.mouseMoved(with: try makeMoveEvent(at: pExposed, in: window))
    surface.flagsChanged(with: cmdDown)
    sendGhosttyCommandClick(ptr)
    nextTurn()
    try assertSheetAndDismiss(in: window, "露出リンク復帰後は同じ経路で起動する")
  }

  /// `modifierAction(keyCode:flags:)` が左右修飾の押下／解放と対象外 keyCode を判定する。
  func testModifierActionDistinguishesLeftRightPressAndRelease() {
    let leftCases: [(Int, NSEvent.ModifierFlags)] = [
      (kVK_CapsLock, .capsLock),
      (kVK_Shift, .shift),
      (kVK_Control, .control),
      (kVK_Option, .option),
      (kVK_Command, .command),
    ]
    for (code, flag) in leftCases {
      XCTAssertEqual(
        SurfaceView.modifierAction(keyCode: UInt16(code), flags: flag), GHOSTTY_ACTION_PRESS)
      XCTAssertEqual(
        SurfaceView.modifierAction(keyCode: UInt16(code), flags: []), GHOSTTY_ACTION_RELEASE)
    }

    let rightCases = [
      RightModifierCase(code: kVK_RightShift, flag: .shift, mask: NX_DEVICERSHIFTKEYMASK),
      RightModifierCase(code: kVK_RightControl, flag: .control, mask: NX_DEVICERCTLKEYMASK),
      RightModifierCase(code: kVK_RightOption, flag: .option, mask: NX_DEVICERALTKEYMASK),
      RightModifierCase(code: kVK_RightCommand, flag: .command, mask: NX_DEVICERCMDKEYMASK),
    ]
    for item in rightCases {
      let rightPressed = NSEvent.ModifierFlags(rawValue: item.flag.rawValue | UInt(item.mask))
      XCTAssertEqual(
        SurfaceView.modifierAction(keyCode: UInt16(item.code), flags: rightPressed),
        GHOSTTY_ACTION_PRESS)
      XCTAssertEqual(
        SurfaceView.modifierAction(keyCode: UInt16(item.code), flags: item.flag),
        GHOSTTY_ACTION_RELEASE,
        "左修飾が残った状態での右修飾解放を RELEASE と判定する")
      XCTAssertEqual(
        SurfaceView.modifierAction(keyCode: UInt16(item.code), flags: []), GHOSTTY_ACTION_RELEASE)
    }

    XCTAssertNil(SurfaceView.modifierAction(keyCode: UInt16(kVK_ANSI_A), flags: [.command]))
  }
}

// MARK: - 補助

extension SurfacePointerTests {
  private struct LinkFixture {
    let window: OrbeWindowFake
    let controller: WindowController
    let tab: WorkspaceTab
    let surface: SurfaceView
  }

  private struct RightModifierCase {
    let code: Int
    let flag: NSEvent.ModifierFlags
    let mask: Int32
  }

  @MainActor
  private func makeLinkSurface() throws -> LinkFixture {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let fixture = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(fixture).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 800, height: 500))
    let controller = WindowController(window: window)
    holdUntilTestEnds(window)
    addTeardownBlock {
      MainActor.assumeIsolated {
        // 失敗時に保留中の非同期 OPEN_URL が window == nil の runModal() へ落ちないよう窓を生かして回収する。
        nextTurn()
        while let sheet = window.attachedSheet {
          window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        }
        _ = controller
      }
    }
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()

    let scriptURL = TestScratch.caseDir.appendingPathComponent("osc8-link.py")
    let script = """
      import select, sys
      link = "\\x1b]8;;orbe-test://static-click\\x1b\\\\LINKTEXT0123\\x1b]8;;\\x1b\\\\"
      sys.stdout.write("\\x1b[H\\x1b[2J\\x1b[3J" + link + "\\r\\nREADY\\r\\n")
      sys.stdout.flush()
      select.select([0], [], [], 30)
      """
    try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    let tabId = try controller.controlSpawn(
      workspaceId: nil, cwd: nil, command: "/usr/bin/python3 \(scriptURL.path)"
    ).get()
    let tab = try XCTUnwrap(controller.controlResolveTab(tabId))
    let surface = try XCTUnwrap(tab.surface)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.makeFirstResponder(surface))
    pumpMain(
      until: {
        (surface.controlReadText(scrollback: false)?.contains("READY") ?? false)
          && surface.cellSize.width > 0 && surface.cellSize.height > 0
      }, timeout: 5, "OSC 8 リンクと cellSize が確定する")
    return LinkFixture(window: window, controller: controller, tab: tab, surface: surface)
  }

  @MainActor
  private func cellCenter(in surface: SurfaceView, col: Int, row: Int) -> NSPoint {
    let local = NSPoint(
      x: surface.cellSize.width * (CGFloat(col) + 0.5),
      y: surface.bounds.maxY - surface.cellSize.height * (CGFloat(row) + 0.5))
    return surface.convert(local, to: nil)
  }

  @MainActor
  private func sendCommandClick(
    at point: NSPoint, on surface: SurfaceView, in window: NSWindow
  ) throws {
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: point, flags: [.command], in: window))
    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: point, flags: [.command], in: window))
  }

  /// `SurfaceView.mouseDown` の `mousePos` で libghostty 内の `cursor_pos` を上書きせず、
  /// 直前のホバー状態のまま左クリックだけを流す観測プローブ。
  private func sendGhosttyCommandClick(_ ptr: ghostty_surface_t) {
    _ = ghostty_surface_mouse_button(
      ptr, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_SUPER)
    _ = ghostty_surface_mouse_button(
      ptr, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, GHOSTTY_MODS_SUPER)
  }

  @MainActor
  private func assertNoSheet(
    in window: OrbeWindowFake, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard window.attachedSheet != nil else { return }
    while let sheet = window.attachedSheet {
      window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    }
    XCTFail(message, file: file, line: line)
  }

  @MainActor
  private func assertSheetAndDismiss(
    in window: OrbeWindowFake, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let sheet = try XCTUnwrap(window.attachedSheet, message, file: file, line: line)
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    XCTAssertNil(window.attachedSheet, file: file, line: line)
  }

  private func makeEnterEvent(at point: NSPoint, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .mouseEntered, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, trackingNumber: 1, userData: nil))
  }

  private func makeMoveEvent(
    at point: NSPoint, flags: NSEvent.ModifierFlags = [], in window: NSWindow
  ) throws -> NSEvent {
    try makeMouseEvent(.mouseMoved, at: point, flags: flags, in: window)
  }

  private func makeMouseEvent(
    _ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 2, clickCount: type == .mouseMoved ? 0 : 1,
        pressure: type == .leftMouseDown ? 1 : 0))
  }

  private func makeFlagsChanged(
    keyCode: UInt16, flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
  }

  private func assertSGRMouseMove(
    _ hex: String, label: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    var bytes: [UInt8] = []
    var idx = hex.startIndex
    while idx < hex.endIndex {
      let next = hex.index(idx, offsetBy: 2)
      guard let byte = UInt8(hex[idx..<next], radix: 16) else {
        return XCTFail("\(label): 16 進デコード失敗 \(hex)", file: file, line: line)
      }
      bytes.append(byte)
      idx = next
    }
    let decoded = String(bytes: bytes, encoding: .utf8) ?? ""
    XCTAssertTrue(
      decoded.hasPrefix("\u{1b}[<35;") && decoded.hasSuffix("M"),
      "\(label): SGR マウス移動レポートが届くこと（実際: \(decoded)）", file: file, line: line)
  }
}
