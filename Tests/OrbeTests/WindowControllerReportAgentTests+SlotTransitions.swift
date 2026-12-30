import AppKit
import OrbeTerminalWire
import XCTest

@testable import Orbe

private struct DormantTicketFixture {
  let wc: WindowController
  let tab: WorkspaceTab
  let ticket: AgentSession
  let cli: FakeAgent
}

extension WindowControllerReportAgentTests {

  private func makeControllerAndDormantTicket(command: String, sessionId: String) throws
    -> DormantTicketFixture
  {
    let ticket = AgentSession(command: command, sessionId: sessionId)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)]),
        WorkspaceState(
          name: "sleeping", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/w", agent: ticket, explicitTitle: nil)]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let cli = try stageFakeAgent(command)
    let wc = WindowController()
    let workspace = try XCTUnwrap(wc.workspaces.first { $0.name == "sleeping" })
    XCTAssertFalse(workspace.activated, "前提: 未 activate の workspace はタブを mount しない")
    let tab = try XCTUnwrap(workspace.tabs.first)
    XCTAssertEqual(tab.terminalBody!.agentSlot, .dormant(ticket), "前提: 復元直後は未消費のチケット")
    return DormantTicketFixture(wc: wc, tab: tab, ticket: ticket, cli: cli)
  }

  private func listTabRow(_ wc: WindowController, tabId: Int) -> [String: Any]? {
    (try? wc.session.controlListTabs(workspaceId: nil).get())?.first {
      $0["tabId"] as? Int == tabId
    }
  }

  private func snapshotAgent(_ tab: WorkspaceTab) -> AgentSession? { tab.tabState().agent }

  func testDormantTicketDiscardsForgedReportOnSlotAndListTabs() throws {
    let f = try makeControllerAndDormantTicket(command: "claude", sessionId: "resume-1")

    f.wc.deliverReport(
      tab: f.tab,
      report: AgentHookReport(
        agent: "codex", state: "waiting", sessionId: "forged",
        message: AgentMessage(text: "synthetic")))

    XCTAssertEqual(f.tab.terminalBody!.agentSlot, .dormant(f.ticket), "報告は破棄され slot は完全に不変")
    let row = try XCTUnwrap(listTabRow(f.wc, tabId: f.tab.id))
    XCTAssertTrue(row["agentState"] is NSNull, "休眠タブに報告状態は載らない")
    XCTAssertEqual(row["agentSessionId"] as? String, "resume-1", "偽の sessionId が resume の鍵を潰さない")
  }

  func testDormantTicketDiscardsClearAndKeepsTicketOnEveryObservedFace() throws {
    let f = try makeControllerAndDormantTicket(command: "claude", sessionId: "resume-1")

    f.wc.deliverReport(tab: f.tab, report: AgentHookReport(agent: "claude", state: "clear"))

    XCTAssertEqual(f.tab.terminalBody!.agentSlot, .dormant(f.ticket), "clear も破棄され slot は完全に不変")
    let row = try XCTUnwrap(listTabRow(f.wc, tabId: f.tab.id))
    XCTAssertTrue(row["agentState"] is NSNull)
    XCTAssertEqual(row["agentSessionId"] as? String, "resume-1")
    XCTAssertEqual(snapshotAgent(f.tab), f.ticket, "休眠のままの保存でチケットの同一性が消えない")
  }

  func testFirstReportWithoutSessionIdGoesLiveButPersistsNothing() throws {
    let (wc, tab) = try makeControllerAndTab()

    wc.deliverReport(tab: tab, report: AgentHookReport(agent: "claude", state: "working"))

    XCTAssertEqual(
      tab.terminalBody!.agentSlot.session, AgentSession(command: "claude", sessionId: nil),
      "CLI 名だけが立つ")
    XCTAssertEqual(tab.agentState, "working")
    XCTAssertTrue(listTabRow(wc, tabId: tab.id)?["agentSessionId"] is NSNull)
    XCTAssertNil(snapshotAgent(wc.current.tabs[0]), "sessionId 未確定の同一性は永続化しない")
  }

  func testFirstHookAfterTicketConsumptionKeepsTheResumeKey() throws {
    let f = try makeControllerAndDormantTicket(command: "claude", sessionId: "resume-1")
    f.tab.recordMaterializationStarted()
    XCTAssertEqual(
      f.tab.terminalBody!.agentSlot, .live(session: f.ticket, report: nil), "前提: 消費済み・初回報告前")
    XCTAssertEqual(
      f.tab.terminalBody!.launch.command, "\(ShellWord.quoted(f.cli.path)) --resume resume-1",
      "CLI をタブの PATH で絶対パスへ解決して再開する")
    XCTAssertNotNil(f.tab.terminalBody!.launch.env["PATH"], "起動環境には PATH が入る")

    f.wc.deliverReport(tab: f.tab, report: AgentHookReport(agent: "claude", state: "working"))

    XCTAssertEqual(f.tab.terminalBody!.agentSlot.session, f.ticket, "同一 CLI の初回報告はチケットの鍵を残す")
    XCTAssertEqual(
      listTabRow(f.wc, tabId: f.tab.id)?["agentSessionId"] as? String, "resume-1")
    XCTAssertEqual(snapshotAgent(f.tab), f.ticket, "永続記録も鍵を保つ")
  }
}
