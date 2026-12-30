import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerTabGroupTests {
  private func restoreTwoWorkspaces() throws -> WindowController {
    let state = { (name: String, cwd: String) in
      WorkspaceState(
        name: name, rootPath: "/tmp", activeTab: 0,
        tabs: [TabState(cwd: cwd, agent: nil, explicitTitle: nil)])
    }
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [state("front", "/tmp/g1"), state("back", "/tmp/g2")])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(terminals: TabTerminalsFake())
  }

  func testCdOfTheLastTabIntoAnExistingGroupReleasesTheOldFaces() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (first, second) = (wc.current.tabs[0], wc.current.tabs[1])
    weak var gone = wc.faces(of: first.group)
    weak var kept = wc.faces(of: second.group)
    XCTAssertNotNil(gone, "前提: 面がある")

    first.report(.pwd("/tmp/g2"))

    XCTAssertTrue(first.group === second.group, "前提: 行き先の連に統合")
    pumpMain(until: { gone == nil }, "無くなった連の面は解放される")
    XCTAssertNotNil(kept, "行き先の連の面は残る")
  }

  func testClosingTheLastTabOfAGroupReleasesItsFaces() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 2)
    let tabs = wc.current.tabs
    weak var gone = wc.faces(of: tabs[0].group)
    weak var kept = wc.faces(of: tabs[2].group)

    wc.session.closeTab(tabs[0], origin: .controlAPI)
    XCTAssertNotNil(gone, "兄弟が残る間は面も残る")

    wc.session.closeTab(tabs[1], origin: .controlAPI)
    pumpMain(until: { gone == nil }, "最後のタブが閉じた連の面は解放される")
    XCTAssertNotNil(kept)
  }

  func testClosingABackgroundWorkspaceReleasesItsFaces() throws {
    let wc = try restoreTwoWorkspaces()
    let index = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "back" })
    weak var gone = wc.faces(of: wc.workspaces[index].tabs[0].group)
    weak var kept = wc.faces(of: wc.current.tabs[0].group)
    XCTAssertNotNil(gone, "前提: 面がある")

    wc.session.closeWorkspace(index, origin: .controlAPI)

    pumpMain(until: { gone == nil }, "閉じた workspace の連の面は解放される")
    XCTAssertNotNil(kept)
  }
}
