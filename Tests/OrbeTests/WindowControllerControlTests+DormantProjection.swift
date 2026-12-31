import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerControlTests {

  func testListWorkspacesFullyMaterializedWorkspaceReportsZeroDormantAgentCount() throws {
    let sleepers = [agentTab("a"), agentTab("b")]
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed("active", tabs: sleepers),
        tabbed("dormant", tabs: sleepers),
      ])
    let active = try XCTUnwrap(wc.workspaces.first { $0.name == "active" })
    XCTAssertTrue(
      waitUntil(5) { active.tabs.allSatisfy(\.activated) }, "前提: active 側は隠れタブも 1 枚ずつ起きる")
    XCTAssertEqual(row(wc, name: "active")?["activated"] as? Bool, true)
    XCTAssertEqual(
      row(wc, name: "active")?["dormantAgentCount"] as? Int, 0,
      "materialize 時に復元由来を解消する")
    XCTAssertEqual(
      row(wc, name: "dormant")?["dormantAgentCount"] as? Int, 2,
      "非活性 WS は永続 agent タブ 2 を保持")
  }

  func testListWorkspacesRepresentsBackgroundMixedWorkspaceOnIndependentAxes() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main"), tabbed("mixed", tabs: [agentTab("sleeping")])])
    let mixedId = try XCTUnwrap(workspaceUUID(row(wc, name: "mixed")?["id"]))

    _ = try wc.session.controlSpawn(
      workspaceId: mixedId, cwd: nil, command: nil, openedByJob: false
    ).get()

    let mixed = try XCTUnwrap(row(wc, name: "mixed"))
    XCTAssertEqual(mixed["active"] as? Bool, false, "前面 workspace は奪わない")
    XCTAssertEqual(mixed["activated"] as? Bool, true, "新規タブは表示せずに起こす")
    XCTAssertEqual(mixed["dormantAgentCount"] as? Int, 1, "既存復元タブは休眠のまま保つ")
    let owner = try XCTUnwrap(wc.workspaces.first { $0.name == "mixed" })
    XCTAssertEqual(owner.tabs.count, 2)
    XCTAssertEqual(owner.tabs.filter(\.activated).count, 1)
  }

  func testListTabsKeepsRequiredFieldsForDormantAndLiveTabs() throws {
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main"), tabbed("dormant", tabs: [agentTab("sleeping")])])
    let rows = try wc.session.controlListTabs(workspaceId: nil).get()
    XCTAssertEqual(
      Set(rows.compactMap { $0["workspaceName"] as? String }), ["main", "dormant"],
      "休眠 workspace のタブも列挙する")
    let required = [
      "tabId", "workspaceId", "workspaceName", "kind", "title", "cwd", "agentState",
      "agentSessionId", "active",
    ]
    for tab in rows {
      for key in required { XCTAssertNotNil(tab[key], "list_tabs は \(key) を保つ") }
    }
  }
}
