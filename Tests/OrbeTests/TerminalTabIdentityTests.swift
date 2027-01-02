import Foundation
import OrbeSessionLog
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class TerminalTabIdentityTests: OrbeTestCase {
  private typealias Transition = WorkspaceTab.IdentityTransition

  private func recording(_ tab: WorkspaceTab) -> () -> [Transition] {
    var log: [Transition] = []
    tab.onEvent = { event in
      if case .identity(let transition, _) = event { log.append(transition) }
    }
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

  func testTheConversationOnTheScreenIsTheOneRecordedForCodexAndAgy() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let log = recording(tab)
    func terminal(_ state: ProgramStatus.State, app: String = "antigravity") {
      tab.terminalBody!.applyProgramStatus(ProgramStatus(state: state, app: app))
    }
    func hook(_ state: String, _ sessionId: String, at date: Date = Date()) {
      tab.terminalBody!.applyReport(
        AgentHookReport(agent: "agy", state: state, sessionId: sessionId), now: date)
    }
    let main = Self.agent("agy", "main")
    let next = Self.agent("agy", "next")
    let resumed = Self.agent("agy", "resumed")
    let delayed = Self.agent("agy", "delayed")

    terminal(.idle)
    hook("working", "left-behind")
    XCTAssertEqual(log(), [], "入力を待つ間に届いた、離れた会話の報告からは会話 ID を採らない")

    terminal(.working)
    hook("working", "main")
    terminal(.blocked)
    terminal(.clear)
    terminal(.working)
    hook("working", "side-question")
    hook("done", "side-question")
    terminal(.idle)
    XCTAssertEqual(log(), [.opened(main)], "横の質問は、待ちや外部エディタを挟んだ後でも、本体の会話 ID を置き換えない")

    terminal(.working)
    hook("working", "next")
    let switched: [Transition] = [
      .opened(main), .closed(main, origin: .agent, reason: nil), .opened(next),
    ]
    XCTAssertEqual(log(), switched, "次のターンの最初の報告で、切り替えた会話に替わる")

    tab.terminalBody!.applyCommandEnd()
    terminal(.working)
    XCTAssertEqual(log(), switched, "シェルに戻っても、fg で戻しても、会話は替わらない")

    hook("done", "resumed")
    XCTAssertEqual(log(), switched, "完了の通知が届くまでは替えない")
    terminal(.done)
    XCTAssertEqual(
      log(), switched + [.closed(next, origin: .agent, reason: nil), .opened(resumed)],
      "完了した会話に合わせる")

    terminal(.working)
    terminal(.done)
    hook("done", "delayed", at: Date(timeIntervalSince1970: 0))
    XCTAssertEqual(
      log().suffix(2), [.closed(resumed, origin: .agent, reason: nil), .opened(delayed)],
      "完了の報告が遅れて読まれ、完了の通知の後に並んでも、完了した会話に合わせる")

    terminal(.idle, app: "codex")
    XCTAssertEqual(log().last, .closed(delayed, origin: .agent, reason: nil))
    XCTAssertEqual(
      tab.terminalBody!.agentSlot.session, AgentSession(command: "codex", sessionId: nil),
      "別の CLI の通知は、前の CLI の会話 ID を引き継がない")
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
      resumeSpawn: { _, _ in nil })
    let log = recording(tab)
    tab.terminalBody!.applyReport(
      AgentHookReport(agent: "claude", state: "idle", sessionId: "s-9"))
    XCTAssertEqual(log(), [], "未消費チケット宛の報告は破棄＝同一性も動かない")
    XCTAssertTrue(tab.terminalBody!.isDormant)
  }

  func testWakingResolvedTicketOpens() {
    let tab = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _, _ in ("claude --resume s-1", [:]) })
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
      resumeSpawn: { _, _ in nil })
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
