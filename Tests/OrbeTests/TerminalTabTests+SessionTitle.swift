import OrbeSessionLog
import XCTest

@testable import Orbe

extension TerminalTabTests {
  func testDisplayAndDerivedTitleFollowFourTierPrecedence() {
    let tab = WorkspaceTab.alone(cwd: "/Users/me/proj/src")
    let id = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    setReportedState(tab, "working", command: "claude", sessionId: "s-1")
    tab.surface!.title = "✳ raw"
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
    tab.onTitleChange = { fired += 1 }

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

  func testSessionTransitionClearsTitlesAfterClosedAndPreservesOtherwise() {
    let id1 = SessionEvent.Agent(command: "claude", sessionId: "s-1")!
    for action in [
      AgentHookReport(agent: "claude", state: "clear"),
      AgentHookReport(agent: "codex", state: "working", sessionId: "c-1"),
      AgentHookReport(agent: "claude", state: "working", sessionId: "s-2"),
    ] {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      setReportedState(tab, "working", command: "claude", sessionId: "s-1")
      tab.surface!.title = "✳ old"
      tab.terminalBody!.applySessionTitle(.found("Old Chat"), for: id1)

      var closedTitle: String?
      var titleFires = 0
      tab.terminalBody!.onIdentityTransition = { transition in
        if case .closed = transition { closedTitle = tab.displayTitle(workspaceRoot: nil) }
      }
      tab.onTitleChange = { titleFires += 1 }
      tab.terminalBody!.applyReport(action)

      XCTAssertEqual(closedTitle, "Old Chat", ".closed 記録時点では旧会話名が生きている")
      XCTAssertNil(tab.terminalBody!.sessionTitle)
      XCTAssertEqual(tab.surface!.title, "")
      XCTAssertEqual(titleFires, 1, "会話名と OSC の両消去を 1 回の通知にまとめる")
    }

    let dormant = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: nil),
      resumeSpawn: { _ in nil })
    dormant.surface!.title = "✳ dormant"
    dormant.terminalBody!.applySessionTitle(.found("Dormant Chat"), for: id1)
    var unresolvedTitle: String?
    var dormantFires = 0
    dormant.terminalBody!.onIdentityTransition = { transition in
      if case .closed(_, origin: .unresolved, _) = transition {
        unresolvedTitle = dormant.displayTitle(workspaceRoot: nil)
      }
    }
    dormant.onTitleChange = { dormantFires += 1 }
    dormant.terminalBody!.applyReport(
      AgentHookReport(agent: "codex", state: "working", sessionId: "x"))
    XCTAssertEqual(dormant.terminalBody!.sessionTitle, "Dormant Chat")
    dormant.recordMaterializationStarted()
    XCTAssertEqual(unresolvedTitle, "Dormant Chat")
    XCTAssertNil(dormant.terminalBody!.sessionTitle)
    XCTAssertEqual(dormant.surface!.title, "")
    XCTAssertEqual(dormantFires, 1)

    let fresh = WorkspaceTab.alone(cwd: "/tmp")
    fresh.surface!.title = "pre-osc"
    setReportedState(fresh, "working", command: "claude", sessionId: nil)
    XCTAssertEqual(fresh.surface!.title, "pre-osc", "初回起動で起動直前の OSC を消さない")
    setReportedState(fresh, "working", command: "claude", sessionId: "s-1")
    XCTAssertEqual(fresh.surface!.title, "pre-osc", "初回 ID 確定で消さない")
    fresh.terminalBody!.applySessionTitle(.found("Active"), for: id1)
    setReportedState(fresh, "done", command: "claude", sessionId: "s-1")
    fresh.recordDetached(origin: .gesture)
    XCTAssertEqual(fresh.terminalBody!.sessionTitle, "Active", "続報と recordDetached は会話名を消さない")
  }
}
