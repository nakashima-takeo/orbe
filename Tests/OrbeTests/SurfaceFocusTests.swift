import AppKit
import XCTest

@testable import Orbe

final class SurfaceFocusTests: OrbeTestCase {
  private static let focusIn = TtyDumpTab.hex("\u{1b}[I")
  private static let focusOut = TtyDumpTab.hex("\u{1b}[O")

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
  }

  func testTerminalHasFocusOnlyWhileFirstResponderOfTheKeyWindow() throws {
    let window = OrbeWindowFake()
    let dump = try dump(.focusReport, window: window)
    XCTAssertEqual(dump.next(), Self.focusOut, "前提: 有効にした時点のフォーカス（無し）が届く")
    XCTAssertTrue(window.makeFirstResponder(dump.tab.surface))
    PhysicalKey.a.type(into: dump.tab.surface!)
    XCTAssertEqual(dump.next(), TtyDumpTab.hex("a"), "ウィンドウが key でない間は first responder でもフォーカスを得ない")

    window.isKey = true
    XCTAssertEqual(dump.next(), Self.focusIn)

    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertEqual(dump.next(), Self.focusOut, "key のウィンドウの中でフォーカスが端末から外れると失う")
    XCTAssertTrue(window.makeFirstResponder(dump.tab.surface))
    XCTAssertEqual(dump.next(), Self.focusIn)

    window.isKey = false
    XCTAssertEqual(dump.next(), Self.focusOut)
  }

  func testTerminalDetachedByWorkspaceSwitchLosesFocusAndRegainsItOnReturn() throws {
    let fixture = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: []),
        WorkspaceState(name: "other", rootPath: "/tmp", activeTab: 0, tabs: []),
      ])
    try JSONEncoder().encode(fixture).write(to: workspacesFile())
    let window = OrbeWindowFake()
    let dump = try TtyDumpTab(in: WindowController(window: window), mode: .focusReport)
    let controller = dump.controller
    let other = try XCTUnwrap(controller.regularWorkspaces.last)
    XCTAssertEqual(dump.next(), Self.focusOut, "前提: 有効にした時点のフォーカス（無し）が届く")
    window.isKey = true
    XCTAssertTrue(window.makeFirstResponder(dump.tab.surface))
    XCTAssertEqual(dump.next(), Self.focusIn, "前提: 端末がフォーカスを持つ")

    XCTAssertNotNil(controller.controlActivateWorkspace(workspaceId: other.id))
    XCTAssertEqual(dump.next(), Self.focusOut)

    _ = try controller.controlFocusTab(tabId: dump.tab.id).get()
    XCTAssertEqual(dump.next(), Self.focusIn)
  }
}
