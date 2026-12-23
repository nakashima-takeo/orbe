import Foundation
import OrbeSessionLog
import XCTest

@testable import Orbe

/// 同一性（command + sessionId）の寿命の遷移が `WorkspaceTab` の 3 メソッドからどう出るかを固定する。
///
/// 壊れると何が起きるか: 記録漏れは `agent-sessions.jsonl` に「生きている」ままの同一性を残し、
/// 閉じたエージェント一覧に生きているセッションが出るか、閉じたものが永久に出ない。
/// 逆に余計な遷移は、同じ 1 つの opened に closed を 2 つ付ける。
final class TerminalTabIdentityTests: OrbeTestCase {
  private typealias Transition = WorkspaceTab.IdentityTransition

  private func recording(_ tab: WorkspaceTab) -> () -> [Transition] {
    var log: [Transition] = []
    tab.terminalBody!.onIdentityTransition = { log.append($0) }
    return { log }
  }

  private let claude = SessionEvent.Agent(command: "claude", sessionId: "s-1")

  // MARK: applyReport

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

  /// 同一性が替わると、前の同一性を閉じてから次を開く。sessionId は発行した CLI に属する値なので、CLI が替われば引き継がない
  /// （引き継ぐと、再開できない CLI と id の組が保存される）。
  func testSessionSwitchClosesThenOpens() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "s-1"))
    let log = recording(tab)
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "idle", sessionId: "s-2"))
    XCTAssertEqual(
      log(),
      [
        .closed(claude, origin: .agent, reason: nil),
        .opened(SessionEvent.Agent(command: "claude", sessionId: "s-2")),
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

  // MARK: recordMaterializationStarted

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

  // MARK: recordDetached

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
