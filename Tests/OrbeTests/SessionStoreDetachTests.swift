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
    only.tabs[0].onEvent = { _ in told = true }

    guard case .invalid = store.closeWorkspace(0, origin: .gesture) else {
      return XCTFail("最後の 1 つは消せない")
    }
    XCTAssertFalse(told, "最後の 1 つは消えないので告げない")
  }
}
