import AppKit
import OrbeTerminalWire
import XCTest

@testable import Orbe

extension TerminalTabTests {

  func testGlyphNilWhenNoActiveState() {
    let none = WorkspaceTab.alone(cwd: "/tmp")
    XCTAssertNil(none.agentStateKind, "nil ならアイコン無し")
    let idle = WorkspaceTab.alone(cwd: "/tmp")
    setReportedState(idle, "idle")
    XCTAssertNil(idle.agentStateKind, "idle はタブに出ない")
  }

  func testGlyphMapsReportedState() {
    for (state, kind) in [
      ("waiting", AgentStateIcon.Kind.waiting), ("working", .working), ("done", .done),
    ] {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      setReportedState(tab, state)
      XCTAssertEqual(tab.agentStateKind, kind)
    }
  }

  func testReportsSettleMessageAndStateChangedAt() throws {
    struct Step {
      let state: String
      var text: String?
      var source: String?
      let shows: String?
      let moves: Bool
      let why: String
    }
    let ask = "赤と青どちらが好きですか"
    let nextAsk = "緑と黄どちらが好きですか"
    let permission = "Claude needs your permission"
    let steps: [Step] = [
      .init(state: "working", shows: nil, moves: true, why: "最初の報告"),
      .init(state: "working", text: "m", shows: "m", moves: false, why: "同じ状態の報告は文言だけ替える"),
      .init(
        state: "waiting", text: ask, source: "tool", shows: ask, moves: true, why: "待ちに入る"),
      .init(
        state: "waiting", text: permission, source: "notification", shows: ask, moves: false,
        why: "通知はツール由来の文言を上書きしない"),
      .init(state: "waiting", shows: ask, moves: false, why: "文言の無い報告もツール由来の文言を消さない"),
      .init(state: "working", shows: nil, moves: true, why: "前の待ちの文言は次の状態に残らない"),
      .init(state: "waiting", shows: nil, moves: true, why: "文言の無い待ち"),
      .init(
        state: "waiting", text: "agent-a", source: "notification", shows: "agent-a", moves: false,
        why: "文言の無い待ちを通知が埋める"),
      .init(
        state: "waiting", text: "agent-b", source: "notification", shows: "agent-b", moves: false,
        why: "通知どうしは上書きし合う"),
      .init(
        state: "waiting", text: ask, source: "tool", shows: ask, moves: false,
        why: "ツール由来の文言は通知を上書きする"),
      .init(
        state: "waiting", text: nextAsk, source: "tool", shows: nextAsk, moves: false,
        why: "ツール由来の文言どうしは、新しい報告のものになる"),
      .init(
        state: "done", text: "PR #142", source: "tool", shows: "PR #142", moves: true, why: "完了の応答"),
      .init(
        state: "waiting", text: permission, source: "notification", shows: permission, moves: true,
        why: "前の状態のツール由来の文言は、次の待ちの通知を妨げない"),
      .init(state: "waiting", shows: nil, moves: false, why: "通知の文言は文言の無い報告で消える"),
    ]
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    var changedAt = Date.distantPast
    for (index, step) in steps.enumerated() {
      let now = Date(timeIntervalSince1970: TimeInterval(index))
      if step.moves { changedAt = now }
      let message = step.text.map { AgentMessage(text: $0, source: step.source) }
      setReportedState(tab, step.state, at: now, message: message)
      let report = try XCTUnwrap(tab.terminalBody!.agentReport)
      XCTAssertEqual(shownMessage(of: tab), step.shows, "\(index): \(step.why)")
      XCTAssertEqual(report.stateChangedAt, changedAt, "\(index): \(step.why)")
    }
  }

  func testAReportIsUsedOnlyWithinTheLimitsOfWhatTheHookSends() {
    let rejected = [
      AgentHookReport(agent: "claude", state: "busy"),
      AgentHookReport(agent: "", state: "done"),
      AgentHookReport(agent: "claude\u{1B}[2J", state: "done"),
      AgentHookReport(agent: String(repeating: "a", count: 65), state: "done"),
      AgentHookReport(
        agent: "claude", state: "done", sessionId: String(repeating: "a", count: 256)),
    ]
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    for report in rejected { tab.terminalBody!.applyReport(report) }
    XCTAssertEqual(tab.terminalBody!.agentSlot, .none)

    let long = "\u{1B}]0;x\u{9B}2J" + String(repeating: "e\u{0301}", count: 1000)
    tab.terminalBody!.applyReport(
      AgentHookReport(
        agent: "claude", state: "done", message: AgentMessage(text: long, source: "unknown")))
    guard case .text(let message)? = tab.terminalBody!.agentReport?.message else {
      return XCTFail("文言が無い")
    }
    XCTAssertTrue(message.text.hasPrefix("]0;x2J"))
    XCTAssertEqual(message.text.unicodeScalars.count, 1000)
    XCTAssertNil(message.source)

    tab.terminalBody!.applyReport(
      AgentHookReport(
        agent: "claude", state: "working", completion: AgentHookReport.Completion(message: long)))
    tab.terminalBody!.applyProgramStatus(ProgramStatus(state: .done, app: "claude-code"))
    XCTAssertEqual(shownMessage(of: tab), message.text, "バックグラウンドの作業を残した応答")
  }

  func testTheTextOfAProgramStatusIsUsedOnlyWithinTheLimitsOfAReport() {
    let long = "\u{1B}]0;x\u{9B}2J" + String(repeating: "e\u{0301}", count: 1000)
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    tab.terminalBody!.applyReport(AgentHookReport(agent: "claude", state: "working"))
    for (text, used) in [
      (long, "]0;x2J" + String(repeating: "e\u{0301}", count: 497)), ("\u{1B} \n", nil),
    ] {
      tab.terminalBody!.applyProgramStatus(
        ProgramStatus(state: .blocked, app: "claude-code", message: text))

      XCTAssertEqual(tab.agentState, "waiting")
      XCTAssertEqual(shownMessage(of: tab), used)
    }
  }

  func testAReportedTimeIsUsedOnlyFromTheEpochToItsArrival() {
    let receivedAt = 1_000_000_000.0
    let times: [(reported: Double?, used: Double)] = [
      (0, 0), (receivedAt - 1, receivedAt - 1), (receivedAt, receivedAt),
      (-1, receivedAt), (receivedAt + 1, receivedAt), (1e20, receivedAt), (-1e20, receivedAt),
      (nil, receivedAt),
    ]
    for time in times {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      var report = AgentHookReport(agent: "claude", state: "working")
      report.reportedAt = time.reported.map(Date.init(timeIntervalSince1970:))

      tab.terminalBody?.applyReport(report, now: Date(timeIntervalSince1970: receivedAt))

      XCTAssertEqual(
        tab.terminalBody?.agentReport?.stateChangedAt, Date(timeIntervalSince1970: time.used),
        "報告の時刻: \(String(describing: time.reported))")
    }
  }

  func testConsumeKeepsWaitingAndWorking() {
    for state in ["waiting", "working"] {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      setReportedState(tab, state)
      tab.consumeDoneState()
      XCTAssertEqual(tab.agentState, state, "\(state) は消費しない")
    }
  }

  func testConsumePreservesAgentSessionForResume() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let session = AgentSession(command: "claude", sessionId: "sess-1")
    setReportedState(tab, "done", command: "claude", sessionId: "sess-1")

    tab.consumeDoneState()

    XCTAssertEqual(tab.agentState, "idle", "done は idle(休止)へ")
    XCTAssertEqual(
      tab.terminalBody!.agentSlot.session, session, "resume 用の同一性（command・sessionId）は保持")
  }

  func testResetSettlesEveryReportedStateToIdle() {
    for state in ["waiting", "working", "done"] {
      let tab = WorkspaceTab.alone(cwd: "/tmp")
      setReportedState(tab, state)
      XCTAssertNotNil(tab.agentStateKind, "前提: タブにグリフが出ている＝リセットできる")

      tab.resetAgentState()

      XCTAssertEqual(tab.agentState, "idle", "\(state) は idle へ")
      XCTAssertNil(tab.agentStateKind, "idle はタブに出ない＝グリフが消える")
    }
  }

  func testResetPreservesIdentityMessageAndStateChangedAt() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let reportedAt = Date(timeIntervalSince1970: 1000)
    let question = AgentMessage(text: "approve?", source: "tool")
    let session = AgentSession(command: "claude", sessionId: "sess-1")
    setReportedState(tab, "waiting", at: reportedAt, message: question, sessionId: "sess-1")

    tab.resetAgentState()

    XCTAssertEqual(tab.agentState, "idle")
    XCTAssertEqual(
      tab.terminalBody!.agentSlot.session, session, "resume 用の同一性（command・sessionId）は保持")
    XCTAssertEqual(tab.terminalBody!.agentSlot.report?.message, .text(question), "文言は保持")
    XCTAssertEqual(
      tab.terminalBody!.agentSlot.report?.stateChangedAt, reportedAt, "報告以外の書き戻しは打刻を進めない")
  }

  func testResetLeavesSlotsWithoutAReportedStateUntouched() {
    let ticket = AgentSession(command: "claude", sessionId: "resume-1")
    let state = TabState(cwd: "/tmp", agent: ticket, explicitTitle: nil)
    let tabs = [
      WorkspaceTab.alone(cwd: "/tmp"),
      WorkspaceTab.alone(restoring: state, resumeSpawn: { _, _ in nil }),
      liveUnreportedTab(session: ticket),
    ]
    for tab in tabs {
      let slot = tab.terminalBody!.agentSlot
      tab.resetAgentState()
      XCTAssertEqual(tab.terminalBody!.agentSlot, slot, "素のシェル / 未消費チケット / 報告前の live には何も生やさない")
    }
  }
}
