import AppKit
import XCTest

@testable import Orbe

final class WindowControllerTabGroupTests: OrbeTestCase {

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  func restore(_ cwds: [String], activeTab: Int = 0) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: activeTab,
          tabs: cwds.map { TabState(cwd: $0, agent: nil, explicitTitle: nil) })
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(terminals: TabTerminalsFake())
  }

  private func cwds(_ wc: WindowController) -> [String] { wc.current.tabs.map(\.cwd) }

  private func colorIndex(_ cwd: String) -> Int {
    WorktreeColor.index(forKey: GitWorktreeRoot.normalizedPath(cwd))
  }

  func testRestoreNormalizesAdjacencyAndProjectsSegments() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g2", "/tmp/g1", "/tmp/g3"], activeTab: 2)

    XCTAssertEqual(cwds(wc), ["/tmp/g1", "/tmp/g1", "/tmp/g2", "/tmp/g3"], "初出順で連へ")
    XCTAssertEqual(
      wc.store.screen.selectedTabIndex(in: wc.current), 1, "保存時 index 2 のタブ（2 枚目の g1）を指し続ける")

    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.strip.ranges, [0..<2, 2..<3, 3..<4])
    XCTAssertEqual(
      wc.statusModel.strip.colorIndices, ["/tmp/g1", "/tmp/g2", "/tmp/g3"].map(colorIndex),
      "連ごとの色番号はその worktree キーから")
  }

  func testNewTabLandsAtSegmentEndAndIsSelected() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)

    wc.session.newTab()

    XCTAssertEqual(cwds(wc), ["/tmp/g1", "/tmp/g1", "/tmp/g1", "/tmp/g2"], "g1 の連の右端（末尾ではない）")
    XCTAssertEqual(wc.store.screen.selectedTabIndex(in: wc.current), 2, "生えたタブが選ばれる")
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.strip.ranges, [0..<3, 3..<4])
    XCTAssertEqual(wc.statusModel.selection, .tab(2))
  }

  func testPwdReportRegroupsTabAndReprojects() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 1)
    let moved = wc.current.tabs[1]

    moved.report(.pwd("/tmp/g3"))

    XCTAssertEqual(cwds(wc), ["/tmp/g1", "/tmp/g1", "/tmp/g3", "/tmp/g2"], "元の連の直右へ")
    XCTAssertTrue(wc.activeTab === moved, "cd したタブを見続ける")
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.strip.ranges, [0..<2, 2..<3, 3..<4])
    XCTAssertEqual(wc.statusModel.selection, .tab(2))

    wc.session.flushSave()
    XCTAssertEqual(
      try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].tabs.map(\.cwd),
      ["/tmp/g1", "/tmp/g1", "/tmp/g3", "/tmp/g2"], "新しい順で保存される")
  }

  func testSegmentReorderMovesWholeRunAndReprojects() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)
    let viewed = wc.current.tabs[0]

    wc.statusModel.onReorderSegment(0, 3)

    XCTAssertEqual(cwds(wc), ["/tmp/g2", "/tmp/g1", "/tmp/g1"], "g1 の連が末尾へ")
    XCTAssertTrue(wc.activeTab === viewed, "active は同じタブ")
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.strip.ranges, [0..<1, 1..<3])
    XCTAssertEqual(wc.statusModel.selection, .tab(1))
  }
}
