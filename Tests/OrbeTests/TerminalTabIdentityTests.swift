import Foundation
import OrbeSessionLog
import XCTest

@testable import Orbe

final class TerminalTabIdentityTests: OrbeTestCase {
  private typealias Transition = WorkspaceTab.IdentityTransition

  private func recording(_ tab: WorkspaceTab) -> () -> [Transition] {
    var log: [Transition] = []
    tab.terminalBody!.onIdentityTransition = { log.append($0) }
    return { log }
  }

  private static func agent(_ command: String, _ sessionId: String) -> SessionEvent.Agent {
    guard let agent = SessionEvent.Agent(command: command, sessionId: sessionId) else {
      preconditionFailure("unsafe fixture sessionId: \(sessionId)")
    }
    return agent
  }

  private let claude = TerminalTabIdentityTests.agent("claude", "s-1")

  func testFirstReportWithSessionIdOpens() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let log = recording(tab)
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle"))
    XCTAssertEqual(log(), [], "sessionId を運ぶ前の稼働はまだ同一性ではない")
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    XCTAssertEqual(log(), [.opened(claude)], "sessionId が付いた瞬間に opened")
    tab.terminalBody!.applyReport(
      AgentHookReport(agent: "claude", state: "working", sessionId: "s-1"))
    XCTAssertEqual(log(), [.opened(claude)], "同じ同一性の続報では何も出ない")
  }

  func testSessionSwitchClosesThenOpens() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    let log = recording(tab)
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "s-2"))
    XCTAssertEqual(
      log(),
      [
        .closed(claude, origin: .agent, reason: nil),
        .opened(Self.agent("claude", "s-2")),
      ], "A→B はこの順で closed(A, agent) → opened(B)")

    tab.terminalBody!.applyReport(AgentHookReport(agent: "codex", state: "idle"))
    XCTAssertEqual(
      tab.terminalBody!.agentSlot.session, AgentSession(command: "codex", sessionId: nil),
      "CLI が替われば前の CLI の id を捨てる")
  }

  func testClearClosesWithReason() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    let log = recording(tab)
    tab.terminalBody!.applyReport(
      AgentHookReport(
        agent: "claude", state: "clear", sessionId: nil, message: nil, reason: "logout"))
    XCTAssertEqual(log(), [.closed(claude, origin: .agent, reason: "logout")])
    XCTAssertEqual(tab.terminalBody!.agentSlot, .none)
    tab.terminalBody!.applyReport(
      AgentHookReport(
        agent: "claude", state: "clear", sessionId: nil, message: nil, reason: "other"))
    XCTAssertEqual(log().count, 1, "既に無い同一性の clear では何も出ない")
  }

  func testDormantDiscardsReportsWithoutTransition() {
    let tab = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _ in nil })
    let log = recording(tab)
    XCTAssertFalse(
      tab.terminalBody!.applyReport(
        AgentHookReport(agent: "claude", state: "idle", sessionId: "s-9")))
    XCTAssertEqual(log(), [], "未消費チケット宛の報告は破棄＝同一性も動かない")
    XCTAssertTrue(tab.terminalBody!.isDormant)
  }

  func testReturnValueIsTheRealStateChange() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    XCTAssertTrue(
      tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "working")))
    XCTAssertFalse(
      tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "working")),
      "同値の連続報告は実変化でない")
    XCTAssertTrue(
      tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "done")))
    XCTAssertTrue(
      tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "clear")))
    XCTAssertFalse(
      tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "clear")))
  }

  func testWakingResolvedTicketOpens() {
    let tab = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _ in ("claude --resume s-1", [:]) })
    let log = recording(tab)
    tab.recordMaterializationStarted()
    XCTAssertEqual(log(), [.opened(claude)])
    tab.recordMaterializationStarted()
    XCTAssertEqual(log().count, 1, "起床は一度きり")
  }

  func testWakingUnresolvedTicketClosesAsUnresolved() {
    let tab = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _ in nil })
    let log = recording(tab)
    tab.recordMaterializationStarted()
    XCTAssertEqual(log(), [.closed(claude, origin: .unresolved, reason: nil)])
    XCTAssertEqual(tab.terminalBody!.agentSlot, .none, "素シェル化")
  }

  func testDetachMirrorsTabCloseOrigin() {
    for (origin, expected) in [
      (TabCloseOrigin.gesture, SessionEvent.CloseOrigin.gesture), (.process, .process),
      (.controlAPI, .controlAPI),
    ] {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      tab.terminalBody!.applyReport(
        AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
      let log = recording(tab)
      tab.recordDetached(origin: origin)
      XCTAssertEqual(log(), [.closed(claude, origin: expected, reason: nil)])
      XCTAssertEqual(tab.terminalBody!.agentSlot.session?.sessionId, "s-1", "slot は触らない")
    }
  }

  func testDetachWithoutIdentityIsSilent() {
    let plain = WorkspaceTab.alone(cwd: "/tmp")
    let plainLog = recording(plain)
    plain.recordDetached(origin: .gesture)
    let unnamed = WorkspaceTab.alone(cwd: "/tmp")
    unnamed.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "working"))
    let unnamedLog = recording(unnamed)
    unnamed.recordDetached(origin: .process)
    XCTAssertEqual(plainLog(), [], "素のシェルは記録しない")
    XCTAssertEqual(unnamedLog(), [], "sessionId 不明のまま閉じたタブは記録しない")
  }

  func testDetachAfterIdentityEndedIsSilent() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    tab.terminalBody!.applyReport(
      AgentHookReport(
        agent: "claude", state: "clear", sessionId: nil, message: nil, reason: "clear"))
    let log = recording(tab)
    tab.recordDetached(origin: .gesture)
    XCTAssertEqual(log(), [], "同一性が既に終わっているタブが閉じても何も書かない")
  }
}
