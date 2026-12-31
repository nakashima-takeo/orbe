import AppKit
import XCTest

@testable import Orbe

final class SurfaceFocusTests: OrbeTestCase {
  private static let focusIn = TtyDumpStream.hex("\u{1b}[I")
  private static let focusOut = TtyDumpStream.hex("\u{1b}[O")

  private func expect(
    _ expected: String, from stream: TtyDumpStream, _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      stream.next(bytes: expected.count / 2, file: file, line: line), expected, message,
      file: file, line: line)
    let marker = "!"
    stream.surface.surface?.paste(marker)
    XCTAssertEqual(
      stream.next(bytes: 1, file: file, line: line), TtyDumpStream.hex(marker),
      "期待した受信データの直後に目印が必要です。", file: file, line: line)
  }

  func testTerminalHasFocusOnlyWhileFirstResponderOfTheKeyWindow() throws {
    let window = OrbeWindowFake()
    let dump = try TtyDumpSurface(in: window, mode: .focusReport)
    expect(Self.focusOut, from: dump.stream, "通知の有効化時はフォーカスなし")
    XCTAssertFalse(window.firstResponder === dump.surface, "初期状態では端末が first responder ではないこと")
    XCTAssertTrue(window.makeFirstResponder(dump.surface))
    PhysicalKey.a.type(into: dump.surface)
    expect(
      TtyDumpStream.hex("a"), from: dump.stream,
      "キーウィンドウ以外では端末が first responder でもフォーカス取得通知なし")

    window.isKey = true
    expect(Self.focusIn, from: dump.stream)

    XCTAssertTrue(window.makeFirstResponder(nil))
    expect(Self.focusOut, from: dump.stream, "キーウィンドウでの first responder 解除時にフォーカス喪失")
    XCTAssertTrue(window.makeFirstResponder(dump.surface))
    expect(Self.focusIn, from: dump.stream)

    window.isKey = false
    expect(Self.focusOut, from: dump.stream)
  }

  func testTerminalDetachedByWorkspaceSwitchLosesFocusAndRegainsItOnReturn() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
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
    expect(Self.focusOut, from: dump.stream, "通知の有効化時はフォーカスなし")
    XCTAssertTrue(window.firstResponder === dump.surface, "初期状態では端末が first responder であること")
    window.isKey = true
    expect(Self.focusIn, from: dump.stream, "ワークスペース切替前に端末がフォーカスを取得")

    XCTAssertNotNil(controller.session.controlActivateWorkspace(workspaceId: other.id))
    expect(Self.focusOut, from: dump.stream)

    _ = try controller.session.controlFocusTab(tabId: dump.tab.id).get()
    expect(Self.focusIn, from: dump.stream)
  }
}
