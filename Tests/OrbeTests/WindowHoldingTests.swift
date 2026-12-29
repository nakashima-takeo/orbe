import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowHoldingTests: OrbeTestCase {
  private struct Released {
    weak var window: NSWindow?
  }

  private nonisolated(unsafe) static var released: [Released] = []

  nonisolated override static func tearDown() {
    XCTAssertFalse(released.isEmpty, "前提: 預けたウィンドウを記録した")
    XCTAssertTrue(released.allSatisfy { $0.window == nil }, "預けたウィンドウはテストの後に解放される")
    released.removeAll()
    super.tearDown()
  }

  func testAnEditorWindowLivesUntilTheTeardownBlocks() {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    hostEditor(tab, width: 600)
    let view = tab.group.view
    Self.released.append(Released(window: view.window))
    addTeardownBlock { @MainActor in XCTAssertNotNil(view.window, "テスト本文の後もウィンドウに載っている") }
  }
}
