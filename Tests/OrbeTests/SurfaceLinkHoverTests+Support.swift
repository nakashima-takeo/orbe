import AppKit
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SurfaceLinkHoverTests {
  struct ClearCase {
    let label: String
    var prepare: () -> Void = {}
    let trigger: () -> Void
    var restore: () -> Void = {}
  }

  func lifecycleClearCases(window: OrbeWindowFake, surface: SurfaceView) -> [ClearCase] {
    [
      ClearCase(
        label: "wantsRendering=false",
        prepare: { surface.wantsRendering = true },
        trigger: {
          XCTAssertTrue(surface.wantsRendering, "前提: wantsRendering が有効である")
          surface.wantsRendering = false
        },
        restore: { surface.wantsRendering = true }),
      ClearCase(label: "viewDidHide", trigger: { surface.viewDidHide() }),
      ClearCase(
        label: "resignFirstResponder",
        prepare: {
          XCTAssertTrue(window.makeFirstResponder(surface), "前提: 端末を firstResponder に設定できる")
        },
        trigger: {
          XCTAssertTrue(
            window.firstResponder === surface,
            "前提: resignFirstResponder 検証前に端末が firstResponder である")
          XCTAssertTrue(window.makeFirstResponder(nil), "前提: 端末の firstResponder を解除できる")
          XCTAssertFalse(window.firstResponder === surface, "前提: 端末から firstResponder が外れた")
        },
        restore: { _ = window.makeFirstResponder(surface) }),
      ClearCase(
        label: "didResignKey",
        prepare: { window.isKey = true },
        trigger: {
          XCTAssertTrue(window.isKey, "前提: ウィンドウが key である")
          window.isKey = false
        },
        restore: { window.isKey = true }),
      ClearCase(
        label: "didResignActive",
        trigger: {
          NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification, object: NSApp)
        }),
    ]
  }

  struct TerminalFixture {
    let window: OrbeWindowFake
    let controller: WindowController
    let tab: WorkspaceTab
    let surface: SurfaceView
    let surfacePtr: ghostty_surface_t
  }

  func makeTerminalFixture(workspaceCount: Int = 1) throws -> TerminalFixture {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let workspaces = (0..<workspaceCount).map { i in
      WorkspaceState(
        name: "ws-\(i)", rootPath: "/tmp", activeTab: 0,
        tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
    }
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 800, height: 500))
    let terminals = TabTerminalsFake()
    terminals.showsScreen = true
    let controller = WindowController(window: window, terminals: terminals)
    holdUntilTestEnds(window)
    addTeardownBlock {
      MainActor.assumeIsolated {
        nextTurn()
        while let sheet = window.attachedSheet {
          window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        }
        _ = controller
        terminals.made.forEach { $0.close() }
      }
    }
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()
    let tab = try XCTUnwrap(controller.activeTab)
    let surface = try XCTUnwrap(controller.surfaceView(of: tab))
    let ptr = try XCTUnwrap(surface.surfacePtr)
    XCTAssertTrue(window.makeFirstResponder(surface))
    return TerminalFixture(
      window: window, controller: controller, tab: tab, surface: surface, surfacePtr: ptr)
  }

  func makeLiveLinksFixture() throws -> TerminalFixture {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 800, height: 500))
    let controller = WindowController(window: window)
    holdUntilTestEnds(window)
    addTeardownBlock {
      MainActor.assumeIsolated {
        nextTurn()
        while let sheet = window.attachedSheet {
          window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        }
        _ = controller
      }
    }
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()

    let scriptURL = TestScratch.caseDir.appendingPathComponent("hover-links.py")
    let script = """
      import select, sys
      osc8 = "\\x1b]8;;orbe-test://hover-e2e\\x1b\\\\OSC8LINK0123\\x1b]8;;\\x1b\\\\"
      regex = "https://example.com/orbe-regex"
      sys.stdout.write("\\x1b[H\\x1b[2J\\x1b[3J" + osc8 + "\\r\\n" + regex + "\\r\\nREADY\\r\\n")
      sys.stdout.flush()
      select.select([0], [], [], 30)
      """
    try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    let tabId = try controller.session.controlSpawn(
      workspaceId: nil, cwd: nil, command: "/usr/bin/python3 \(scriptURL.path)", openedByJob: false
    ).get()
    let tab = try XCTUnwrap(controller.session.controlResolveTab(tabId))
    let surface = try XCTUnwrap(controller.surfaceView(of: tab))
    let ptr = try XCTUnwrap(surface.surfacePtr)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.makeFirstResponder(surface))
    pumpMain(
      until: {
        tab.screenText(scrollback: false).contains("READY")
          && surface.cellSize.width > 0 && surface.cellSize.height > 0
      }, timeout: 5, "OSC 8 と正規表現リンクおよび cellSize が確定する")
    return TerminalFixture(
      window: window, controller: controller, tab: tab, surface: surface, surfacePtr: ptr)
  }

  func surfacePoint(_ surface: SurfaceView, x: CGFloat, y: CGFloat) -> NSPoint {
    surface.convert(NSPoint(x: x, y: y), to: nil)
  }

  func cellCenter(in surface: SurfaceView, col: Int, row: Int) -> NSPoint {
    let local = NSPoint(
      x: surface.cellSize.width * (CGFloat(col) + 0.5),
      y: surface.bounds.maxY - surface.cellSize.height * (CGFloat(row) + 0.5))
    return surface.convert(local, to: nil)
  }

  func visibleHoverText(_ surface: SurfaceView) -> String? {
    guard let overlay = surface.linkHover, !overlay.isHidden, let display = overlay.model.display
    else { return nil }
    return display.runs.map(\.text).joined()
  }

  func showHover(
    _ url: String, on surface: SurfaceView, ptr: ghostty_surface_t,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertTrue(dispatchMouseOverLink(url, surface: ptr), file: file, line: line)
    nextTurn()
    XCTAssertEqual(visibleHoverText(surface), url, "前提: ホバーが表示されている", file: file, line: line)
  }

  func dispatchMouseOverLink(_ raw: String, surface: ghostty_surface_t) -> Bool {
    var bytes = Array(raw.utf8)
    return dispatchMouseOverLink(bytes: &bytes, mutateAfter: nil, surface: surface)
  }

  func dispatchMouseOverLink(
    bytes: inout [UInt8], mutateAfter: UInt8?, surface: ghostty_surface_t
  ) -> Bool {
    let count = bytes.count
    let handled = bytes.withUnsafeMutableBufferPointer { buf -> Bool in
      let ptr = buf.baseAddress.map { UnsafePointer<CChar>(OpaquePointer($0)) }
      var target = ghostty_target_s()
      target.tag = GHOSTTY_TARGET_SURFACE
      target.target.surface = surface
      var action = ghostty_action_s()
      action.tag = GHOSTTY_ACTION_MOUSE_OVER_LINK
      action.action.mouse_over_link = ghostty_action_mouse_over_link_s(url: ptr, len: count)
      let result = Ghostty.shared.handleAction(nil, target, action)
      if let fill = mutateAfter {
        buf.initialize(repeating: fill)
      }
      return result
    }
    return handled
  }

  func dispatchEmptyMouseOverLink(surface: ghostty_surface_t) -> Bool {
    var target = ghostty_target_s()
    target.tag = GHOSTTY_TARGET_SURFACE
    target.target.surface = surface
    var action = ghostty_action_s()
    action.tag = GHOSTTY_ACTION_MOUSE_OVER_LINK
    action.action.mouse_over_link = ghostty_action_mouse_over_link_s(url: nil, len: 0)
    return Ghostty.shared.handleAction(nil, target, action)
  }

  func makeMouseEvent(
    _ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 2, clickCount: type == .mouseMoved ? 0 : 1,
        pressure: type == .leftMouseDown ? 1 : 0))
  }

  func makeExitEvent(at point: NSPoint, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .mouseExited, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, trackingNumber: 1, userData: nil))
  }

  func makeFlagsChanged(
    keyCode: UInt16, flags: NSEvent.ModifierFlags, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
  }

  func makeScrollEvent(dy: Int32) throws -> NSEvent {
    let cg = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line,
        wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0))
    return try XCTUnwrap(NSEvent(cgEvent: cg))
  }
}
