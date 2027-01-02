import OrbeTerminalWire
import XCTest

@testable import Orbe

final class SessionStoreTabEnumerationTests: OrbeTestCase {

  func testPresentSessionIdsSpanLiveAndDormantTabsOfEveryWorkspace() {
    let live = Workspace(name: "live", rootPath: "/tmp")
    let liveTab = WorkspaceTab.alone(cwd: "/tmp")
    liveTab.terminalBody!.applyReport(
      AgentHookReport(agent: "claude", state: "idle", sessionId: "l-1"))
    let unnamed = WorkspaceTab.alone(cwd: "/tmp")
    unnamed.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle"))
    live.tabs = [liveTab, unnamed, WorkspaceTab.alone(cwd: "/tmp")]
    let dormant = Workspace(name: "dormant", rootPath: "/tmp")
    dormant.tabs = [
      WorkspaceTab.alone(
        restoring: TabState(
          cwd: "/tmp", agent: AgentSession(command: "codex", sessionId: "d-1"), explicitTitle: nil),
        resumeSpawn: { _, _ in nil })
    ]

    let store = SessionStore(workspaces: [live, dormant], activeWorkspace: 0)
    XCTAssertEqual(store.presentSessionIds, ["l-1", "d-1"])
  }
}
