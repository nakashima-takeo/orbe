import OrbeTerminalWire
import XCTest

@testable import Orbe

final class SessionStoreDetachTests: OrbeTestCase {
  private func agentTab(_ id: String) -> WorkspaceTab {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: id))
    return tab
  }

  func testInvalidCloseWorkspaceTellsNobody() {
    let only = Workspace(name: "only", rootPath: "/tmp")
    only.tabs = [agentTab("a")]
    let store = SessionStore(workspaces: [only], activeWorkspace: 0)
    var told = false
    only.tabs[0].terminalBody!.onIdentityTransition = { _, _ in told = true }

    XCTAssertEqual(store.closeWorkspace(0, origin: .gesture), .invalid)
    XCTAssertFalse(told, "最後の 1 つは消えないので告げない")
  }
}
