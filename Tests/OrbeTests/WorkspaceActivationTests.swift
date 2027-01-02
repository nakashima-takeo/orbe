import XCTest

@testable import Orbe

@MainActor
final class WorkspaceActivationTests: OrbeTestCase {
  private let noResume: WorkspaceTab.ResumeSpawn = { _, _ in nil }

  private func restoredTab(agentId: String) -> WorkspaceTab {
    WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "unknown", sessionId: agentId),
        explicitTitle: nil),
      resumeSpawn: noResume)
  }

  func testRecordMaterializationValidatesOwnershipAndIsIdempotent() {
    let owned = Workspace(name: "owned", rootPath: "/tmp")
    let target = restoredTab(agentId: "a")
    let sibling = restoredTab(agentId: "c")
    owned.tabs = [target, sibling]
    owned.lastUsedAt = Date(timeIntervalSinceReferenceDate: 123)
    let other = Workspace(name: "other", rootPath: "/tmp")
    let foreignTab = restoredTab(agentId: "d")
    other.tabs = [foreignTab]
    let store = SessionStore(
      workspaces: [owned, other], activeWorkspace: 0, selections: [owned.id: .tab(sibling)])

    XCTAssertTrue(store.recordMaterialization(of: target, in: owned))
    XCTAssertTrue(target.activated)
    XCTAssertTrue(owned.activated)
    XCTAssertFalse(target.terminalBody!.isDormant)
    XCTAssertFalse(sibling.activated)
    XCTAssertTrue(sibling.terminalBody!.isDormant)
    XCTAssertEqual(store.screen.selectedTabIndex(in: owned), 1)
    XCTAssertEqual(owned.lastUsedAt, Date(timeIntervalSinceReferenceDate: 123))

    XCTAssertTrue(store.recordMaterialization(of: target, in: owned), "同じ遷移は冪等")
    XCTAssertFalse(store.recordMaterialization(of: foreignTab, in: owned), "所有 workspace が違う")

    let outside = Workspace(name: "outside", rootPath: "/tmp")
    let outsideTab = restoredTab(agentId: "e")
    outside.tabs = [outsideTab]
    XCTAssertFalse(store.recordMaterialization(of: outsideTab, in: outside), "store 外は変更しない")
    XCTAssertFalse(foreignTab.activated)
    XCTAssertFalse(outsideTab.activated)
    XCTAssertTrue(foreignTab.terminalBody!.isDormant)
    XCTAssertTrue(outsideTab.terminalBody!.isDormant)
  }

  func testSelectionAndWorkspaceUseDoNotMaterializeTabs() throws {
    let ws = Workspace(name: "w", rootPath: "/tmp")
    ws.tabs = [WorkspaceTab.alone(cwd: "/tmp"), WorkspaceTab.alone(cwd: "/tmp")]
    ws.lastUsedAt = Date(timeIntervalSinceReferenceDate: 1)
    let store = SessionStore(workspaces: [ws], activeWorkspace: 0)

    XCTAssertTrue(store.recordSelection(.tab(ws.tabs[1]), inWorkspaceAt: 0))
    XCTAssertEqual(store.screen.selectedTabIndex(in: ws), 1)
    XCTAssertGreaterThan(try XCTUnwrap(ws.lastUsedAt), Date(timeIntervalSinceReferenceDate: 1))
    XCTAssertFalse(ws.activated)
    XCTAssertTrue(ws.tabs.allSatisfy { !$0.activated })

    let outside = Workspace(name: "outside", rootPath: "/tmp")
    XCTAssertFalse(store.recordWorkspaceUse(outside))
    XCTAssertNil(outside.lastUsedAt)
  }

  func testMaterializationMovesRestoredAgentsFromDormantToLiveWithoutDoubleCounting() {
    let ws = Workspace(name: "mixed", rootPath: "/tmp")
    let liveA = restoredTab(agentId: "a")
    let liveB = restoredTab(agentId: "b")
    let dormant = restoredTab(agentId: "c")
    let plain = WorkspaceTab.alone(
      restoring: TabState(cwd: "/tmp", agent: nil, explicitTitle: nil), resumeSpawn: noResume)
    ws.tabs = [liveA, liveB, dormant, plain]

    XCTAssertEqual(ws.agentCounts(adding: []), [:])
    XCTAssertEqual(ws.dormantAgentCount(), 3, "起きていない素のシェルは数えない")

    liveA.recordMaterializationStarted()
    liveB.recordMaterializationStarted()
    XCTAssertFalse(liveA.terminalBody!.isDormant)
    XCTAssertEqual(ws.dormantAgentCount(), 1)
    XCTAssertEqual(ws.agentCounts(adding: []), [:], "hook 報告前は live 状態も 0")

    setReportedState(liveA, "working")
    setReportedState(liveB, "waiting")
    XCTAssertEqual(ws.agentCounts(adding: []), ["working": 1, "waiting": 1])
    XCTAssertEqual(ws.dormantAgentCount(), 1, "live と休眠は別軸で二重計上しない")

    liveA.recordMaterializationStarted()
    XCTAssertEqual(ws.agentCounts(adding: []), ["working": 1, "waiting": 1])
    XCTAssertEqual(ws.dormantAgentCount(), 1)
  }

  func testLiveRollupCountsEachTabAndUsesCanonicalOrder() {
    let ws = Workspace(name: "live", rootPath: "/tmp")
    for state in ["idle", "done", "working", "waiting", "working"] {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      tab.recordMaterializationStarted()
      setReportedState(tab, state)
      ws.tabs.append(tab)
    }

    XCTAssertEqual(ws.agentCounts(adding: []), ["working": 2, "waiting": 1, "done": 1, "idle": 1])
    let ordered = AgentRollup.ordered(AgentRollup.grandTotal(of: [ws], adding: []))
    XCTAssertEqual(ordered.map(\.state), ["working", "waiting", "done", "idle"])
    XCTAssertEqual(ordered.map(\.count), [2, 1, 1, 1])
  }

  func testRemovingTabsImmediatelyRecomputesActivationAndDormantCount() {
    let active = Workspace(name: "front", rootPath: "/tmp")
    active.tabs = [WorkspaceTab.alone(cwd: "/tmp")]
    active.tabs[0].recordMaterializationStarted()

    let background = Workspace(name: "back", rootPath: "/tmp")
    let liveA = WorkspaceTab.alone(cwd: "/tmp")
    let liveB = WorkspaceTab.alone(cwd: "/tmp")
    liveA.recordMaterializationStarted()
    liveB.recordMaterializationStarted()
    let dormant = restoredTab(agentId: "sleeping")
    background.tabs = [liveA, liveB, dormant]
    background.lastUsedAt = Date(timeIntervalSinceReferenceDate: 456)
    let store = SessionStore(workspaces: [active, background], activeWorkspace: 0)

    guard case .activeSelectionUnchanged = store.removeTab(liveA, origin: .controlAPI) else {
      return XCTFail("background close")
    }
    XCTAssertTrue(background.activated, "live が 1 枚残る")
    XCTAssertEqual(background.dormantAgentCount(), 1)

    guard case .activeSelectionUnchanged = store.removeTab(liveB, origin: .controlAPI) else {
      return XCTFail("background close")
    }
    XCTAssertFalse(background.activated, "最後の live が消えれば dormant だけに戻る")
    XCTAssertEqual(background.dormantAgentCount(), 1)
    XCTAssertEqual(background.lastUsedAt, Date(timeIntervalSinceReferenceDate: 456))

    guard case .activeSelectionUnchanged = store.removeTab(dormant, origin: .controlAPI) else {
      return XCTFail("background close")
    }
    XCTAssertFalse(background.activated)
    XCTAssertEqual(background.dormantAgentCount(), 0)
    XCTAssertTrue(background.tabs.isEmpty)
  }

  func testRemovingUnknownTabChangesNothing() {
    let ws = Workspace(name: "w", rootPath: "/tmp")
    let owned = restoredTab(agentId: "a")
    ws.tabs = [owned]
    ws.lastUsedAt = Date(timeIntervalSinceReferenceDate: 789)
    let store = SessionStore(workspaces: [ws], activeWorkspace: 0)

    guard case .notFound = store.removeTab(WorkspaceTab.alone(cwd: "/tmp"), origin: .controlAPI)
    else {
      return XCTFail("unknown tab")
    }
    XCTAssertEqual(ws.tabs.count, 1)
    XCTAssertTrue(ws.tabs[0] === owned)
    XCTAssertFalse(ws.activated)
    XCTAssertEqual(ws.dormantAgentCount(), 1)
    XCTAssertEqual(ws.lastUsedAt, Date(timeIntervalSinceReferenceDate: 789))
  }
}
