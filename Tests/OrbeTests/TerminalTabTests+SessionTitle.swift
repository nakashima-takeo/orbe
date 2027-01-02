import OrbeSessionLog
import OrbeTerminalWire
import XCTest

@testable import Orbe

extension TerminalTabTests {
  func testDisplayAndDerivedTitleFollowFourTierPrecedence() {
    let tab = WorkspaceTab.alone(cwd: "/Users/me/proj/src")
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    setReportedState(tab, "working", command: "claude", sessionId: "s-1")
    tab.report(.title("✳ raw"))
    tab.terminalBody!.applySessionTitle(.found("会話名"), for: id)

    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "会話名", "② 会話名が ③ OSC より優先")
    tab.explicitTitle = "手動名"
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "手動名", "① 明示が ② 会話名より優先")
    XCTAssertEqual(
      tab.derivedTitle(workspaceRoot: "/Users/me/proj"), "会話名",
      "derivedTitle（⌘R プレースホルダ）は明示を除いた ② 会話名を返す")

    tab.explicitTitle = ""
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "会話名", "空明示は ② 会話名へ戻る")
    tab.terminalBody!.applySessionTitle(.absent, for: id)
    XCTAssertEqual(tab.displayTitle(workspaceRoot: "/Users/me/proj"), "✳ raw", "会話名不在で ③ OSC へ降りる")
  }

  func testApplySessionTitleGuardsIdentityPreservesUnavailableAndNotifiesOnRealChange() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let current = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    let stale = SessionEvent.Agent(command: "claude", sessionId: "s-old")!
    setReportedState(tab, "working", command: "claude", sessionId: "s-1")

    var fired = 0
    tab.onEvent = { event in
      if case .titleChanged = event { fired += 1 }
    }

    tab.terminalBody!.applySessionTitle(.found("stale"), for: stale)
    XCTAssertNil(tab.terminalBody!.sessionTitle, "不一致な同一性の遅延結果は捨てる")
    XCTAssertEqual(fired, 0)

    tab.terminalBody!.applySessionTitle(.found("  \u{202E}Title\nLine  "), for: current)
    XCTAssertEqual(tab.terminalBody!.sessionTitle, "Title Line")
    XCTAssertEqual(fired, 1)

    tab.terminalBody!.applySessionTitle(.found("Title Line"), for: current)
    tab.terminalBody!.applySessionTitle(.unavailable, for: current)
    XCTAssertEqual(tab.terminalBody!.sessionTitle, "Title Line", ".unavailable は既存会話名を維持する")
    XCTAssertEqual(fired, 1, "同値・.unavailable では通知しない")

    tab.terminalBody!.applySessionTitle(.found("\u{202E}\t "), for: current)
    XCTAssertNil(tab.terminalBody!.sessionTitle, "無害化後空は nil へ退避する")
    XCTAssertEqual(fired, 2)

    tab.explicitTitle = "pin"
    tab.explicitTitle = "pin"
    XCTAssertEqual(fired, 3, "explicitTitle は実変化時のみ通知する")
  }

  func testSessionTransitionClearsOnlyTheConversationNameAfterClosed() {
    let id1 = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    let endings: [(command: String, end: (WorkspaceTab) -> Void)] = [
      ("claude", { clearAgentState($0) }),
      ("claude", { setReportedState($0, "working", command: "codex", sessionId: "c-1") }),
      ("claude", { setReportedState($0, "working", command: "claude", sessionId: "s-2") }),
      ("claude", { $0.report(.exitedStayingOpen) }),
      (
        "claude",
        { $0.terminalBody!.applyProgramStatus(ProgramStatus(state: .idle, app: "codex")) }
      ),
      (
        "codex",
        { tab in
          tab.terminalBody!.applyProgramStatus(ProgramStatus(state: .working, app: "codex"))
          setReportedState(tab, "done", command: "codex", sessionId: "s-2")
          tab.terminalBody!.applyProgramStatus(ProgramStatus(state: .done, app: "codex"))
        }
      ),
    ]
    for (command, end) in endings {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      setReportedState(tab, "working", command: command, sessionId: "s-1")
      tab.report(.title("✳ old"))
      tab.terminalBody!.applySessionTitle(
        .found("Old Chat"), for: SessionEvent.Agent(command: command, sessionId: "s-1")!)

      var closedTitle: String?
      var titleFires = 0
      tab.onEvent = { [unowned tab] event in
        switch event {
        case .identity(.closed, _): closedTitle = tab.displayTitle(workspaceRoot: nil)
        case .titleChanged: titleFires += 1
        default: break
        }
      }
      end(tab)

      XCTAssertEqual(closedTitle, "Old Chat", ".closed 記録時点では旧会話名が生きている")
      XCTAssertNil(tab.terminalBody!.sessionTitle)
      XCTAssertEqual(tab.displayTitle(workspaceRoot: nil), "✳ old", "アプリ報告タイトルは残る")
      XCTAssertEqual(titleFires, 1)
    }

    let fresh = WorkspaceTab.alone(cwd: "/tmp")
    setReportedState(fresh, "working", command: "claude", sessionId: "s-1")
    fresh.terminalBody!.applySessionTitle(.found("Active"), for: id1)
    setReportedState(fresh, "done", command: "claude", sessionId: "s-1")
    fresh.recordDetached(origin: .gesture)
    XCTAssertEqual(fresh.terminalBody!.sessionTitle, "Active", "続報と recordDetached は会話名を消さない")
  }

  func testATicketThatCannotBeResumedLosesOnlyTheConversationNameAfterClosed() {
    let id1 = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    let dormant = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _, _ in nil })
    dormant.report(.title("✳ dormant"))
    dormant.terminalBody!.applySessionTitle(.found("Dormant Chat"), for: id1)
    var unresolvedTitle: String?
    var dormantFires = 0
    dormant.onEvent = { [unowned dormant] event in
      switch event {
      case .identity(.closed(_, origin: .unresolved, _), _):
        unresolvedTitle = dormant.displayTitle(workspaceRoot: nil)
      case .titleChanged: dormantFires += 1
      default: break
      }
    }
    dormant.terminalBody!.applyReport(
      AgentHookReport(agent: "codex", state: "working", sessionId: "x"))
    XCTAssertEqual(dormant.terminalBody!.sessionTitle, "Dormant Chat")
    dormant.recordMaterializationStarted()
    XCTAssertEqual(unresolvedTitle, "Dormant Chat")
    XCTAssertNil(dormant.terminalBody!.sessionTitle)
    XCTAssertEqual(dormant.displayTitle(workspaceRoot: nil), "✳ dormant")
    XCTAssertEqual(dormantFires, 1)
  }

  func testReportsDeliveredTogetherCloseEachConversationUnderItsOwnTitle() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    setReportedState(tab, "working", command: "claude", sessionId: "s-1")
    tab.terminalBody!.applySessionTitle(
      .found("Old Chat"), for: SessionEvent.Agent(command: "claude", sessionId: "s-1")!)
    var closed: [String] = []
    tab.onEvent = { [unowned tab] event in
      if case .identity(.closed(let agent, _, _), _) = event {
        closed.append("\(agent.sessionId): \(tab.displayTitle(workspaceRoot: "/tmp"))")
      }
    }

    tab.terminalBody!.applyReports(
      [
        AgentHookReport(agent: "claude", state: "clear"),
        AgentHookReport(agent: "claude", state: "working", sessionId: "s-2"),
        AgentHookReport(agent: "claude", state: "clear"),
      ].map { .hook($0.bytes) })

    XCTAssertEqual(closed, ["s-1: Old Chat", "s-2: tmp"])
  }
}
