import XCTest

@testable import Orbe

final class WindowControllerContentBackstopTests: OrbeTestCase {

  func testBackstopFollowsTabPresenceBothWays() throws {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)]),
        WorkspaceState(name: "empty", rootPath: "/tmp", activeTab: 0, tabs: []),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let wc = WindowController()
    XCTAssertFalse(wc.model.contentIsEmpty, "復元アクティブ（タブあり）は backstop なし")
    wc.session.switchWorkspace(to: 1)
    XCTAssertTrue(wc.model.contentIsEmpty, "0タブへ切替で backstop が立つ")
    wc.session.switchWorkspace(to: 0)
    XCTAssertFalse(wc.model.contentIsEmpty, "タブありへ戻ると backstop が下がる")
  }

  func testClosingTheLastTabRaisesTheBackstop() throws {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    let tab = try XCTUnwrap(wc.current.tabs.first)

    guard case .success = wc.session.controlCloseTab(tabId: tab.id) else {
      return XCTFail("close_tab は success")
    }

    XCTAssertTrue(wc.model.contentIsEmpty, "0 タブで backstop が立つ")
    XCTAssertEqual(wc.model.content.subviews, [], "閉じたタブの画面は残らない")
  }
}
