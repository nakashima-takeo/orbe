import AppKit
import XCTest

@testable import Orbe

extension WindowControllerWorkspaceTests {
  /// 0 タブ workspace は前面にあっても休眠扱いで減光し、数えるものが無いので dormant チップは出さない。
  func testPaletteTreatsForegroundEmptyWorkspaceAsDormantWithoutChip() throws {
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(name: "empty", rootPath: "/tmp", activeTab: 0, tabs: [])
        ]))
    let wc = WindowController()
    wc.showWorkspacePalette()
    let item = try XCTUnwrap(wc.model.workspacePalette?.items.first { $0.name == "empty" })
    XCTAssertTrue(item.isActive, "現在前面である")
    XCTAssertTrue(item.live.dormant, "起床済みタブは 0")
    XCTAssertTrue(item.live.rollup.isEmpty, "復元 agent も 0 なので chip は出さない")
  }
}
