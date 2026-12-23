import AppKit
import XCTest

@testable import Orbe

/// タブのエージェント状態の読み（タブグリフ）、報告の反映（`TerminalTabBody.applyReport`）、`idle` への書き戻し
/// （`WorkspaceTab+Agent`）。
///
/// `idle` への書き戻しの入口は 2 つ——タブ活性化による done のフォーカス消費（自動）と、
/// タブのコンテキストメニューによるリセット（ユーザー操作）。どちらも同一性・文言・
/// 状態変化時刻を保ったまま state だけを `idle` に落とす。ここが崩れると resume できない agent が生まれるか、
/// Attention の並びが書き戻しのたびに先頭へ跳ねる。
///
/// `agent_state` 制御イベントとして何が流れるかは `AgentStateEmitTests` が、
/// メニューからの配線（宛先の解決・chrome 再投影）は `ChromeTabContextMenuTests` が持つ。
extension TerminalTabTests {

  // MARK: - agentStateKind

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

  // MARK: - applyReport（文言と状態変化の時刻）

  /// 文言と状態変化の時刻は、状態が替わる報告で決め直す。同じ状態の報告が続くあいだ、時刻は動かず、文言は新しい報告のもの
  /// になる。ただし、ツール由来（`"tool"`）の文言は、ツール由来でない報告では替わらない。
  ///
  /// 崩れると、質問の文言が数秒後の通知の定型文で上書きされる・答え終えた待ちの文言が残る・Attention の並びと経過時間が報告の
  /// たびに動く、のいずれかになる。出所の語は orbe-report が送る文字列なので、語そのものを書く。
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
      XCTAssertEqual(report.message?.text, step.shows, "\(index): \(step.why)")
      XCTAssertEqual(report.stateChangedAt, changedAt, "\(index): \(step.why)")
    }
  }

  // MARK: - consumeDoneState

  func testConsumeSettlesDoneToIdle() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    setReportedState(tab, "done")

    tab.consumeDoneState()

    XCTAssertEqual(tab.agentState, "idle", "done は idle(休止)へ")
    XCTAssertNil(tab.agentStateKind, "idle はタブに出ない＝done バッジが消える")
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

  // MARK: - resetAgentState（タブのコンテキストメニューによるリセット）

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
    XCTAssertEqual(tab.terminalBody!.agentSlot.report?.message, question, "文言は保持")
    XCTAssertEqual(
      tab.terminalBody!.agentSlot.report?.stateChangedAt, reportedAt, "報告以外の書き戻しは打刻を進めない")
  }

  func testResetLeavesSlotsWithoutAReportedStateUntouched() {
    let ticket = AgentSession(command: "claude", sessionId: "resume-1")
    let state = TabState(cwd: "/tmp", agent: ticket, explicitTitle: nil)
    let tabs = [
      WorkspaceTab.alone(cwd: "/tmp"),
      WorkspaceTab.alone(restoring: state, resumeSpawn: { _ in nil }),
      liveUnreportedTab(session: ticket),
    ]
    for tab in tabs {
      let slot = tab.terminalBody!.agentSlot
      tab.resetAgentState()
      XCTAssertEqual(tab.terminalBody!.agentSlot, slot, "素のシェル / 未消費チケット / 報告前の live には何も生やさない")
    }
  }

  /// グリフの出ていないタブはリセットするものを持たない（メニュー項目の無効条件と同じ集合）。
  func testGlyphlessTabHasNothingToReset() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let reportedAt = Date(timeIntervalSince1970: 1000)
    setReportedState(tab, "idle", at: reportedAt)
    XCTAssertNil(tab.agentStateKind, "前提: idle だけのタブにグリフは出ない")

    tab.resetAgentState()

    XCTAssertEqual(tab.agentState, "idle")
    XCTAssertEqual(
      tab.terminalBody!.agentSlot.report?.stateChangedAt, reportedAt, "打刻も動かない＝何も起きていない")
  }
}
