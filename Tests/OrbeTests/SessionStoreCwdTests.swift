import XCTest

@testable import Orbe

final class SessionStoreCwdTests: OrbeTestCase {

  private func makeStore(rootPath: String, tabs: [WorkspaceTab], selected: Int = 0) -> SessionStore
  {
    let ws = Workspace(name: "ws", rootPath: rootPath)
    ws.tabs = tabs
    let selections: [UUID: ScreenState.Selection] =
      tabs.indices.contains(selected) ? [ws.id: .tab(tabs[selected])] : [:]
    return SessionStore(workspaces: [ws], activeWorkspace: 0, selections: selections)
  }

  func testZeroTabsFallsBackToWorkspaceRootPath() {
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [])
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/ws-root")
  }

  func testTildeTypedAsTheRootResolvesToHome() {
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [])
    store.setWorkspaceDir(0, to: "~/proj")
    XCTAssertEqual(
      store.baseDirectory(inWorkspaceAt: 0),
      FileManager.default.homeDirectoryForCurrentUser.path + "/proj")
  }

  func testSelectedTabCwdWinsOverOtherTabsAndRootPath() {
    let store = makeStore(
      rootPath: "/tmp/ws-root",
      tabs: [WorkspaceTab.alone(cwd: "/tmp/other"), WorkspaceTab.alone(cwd: "/tmp/tab-cwd")],
      selected: 1)
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/tab-cwd")
  }

  func testReportedPwdWinsOverInitialCwd() {
    let tab = WorkspaceTab.alone(cwd: "/tmp/tab-cwd")
    tab.report(.pwd("/tmp/reported"))
    let store = makeStore(rootPath: "/tmp/ws-root", tabs: [tab])
    XCTAssertEqual(store.baseDirectory(inWorkspaceAt: 0), "/tmp/reported")
  }
}
