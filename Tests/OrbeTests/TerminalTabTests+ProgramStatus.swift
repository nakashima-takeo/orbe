import OrbeTerminalWire
import XCTest

@testable import Orbe

extension TerminalTabTests {
  private enum Input {
    case hook(AgentHookReport)
    case terminal(ProgramStatus)
    case seesDone
    case reset
  }

  private struct Step {
    let input: Input
    var at: TimeInterval = 0
    let state: String?
    var since: TimeInterval = 0
    var shows: String?
  }

  private static let approval = "approve Bash: rm -rf build"
  private static let question = "赤と青どちらが好きですか"
  private static let notificationText = "Claude needs your permission"

  private static let notification = hook(
    "waiting", message: AgentMessage(text: notificationText, source: "notification"))
  private static let approvalOpens = terminal(.blocked, kind: .permission, message: approval)

  private static func hook(
    _ state: String, agent: String = "claude", message: AgentMessage? = nil
  ) -> Input {
    .hook(AgentHookReport(agent: agent, state: state, message: message))
  }

  private static func terminal(
    _ state: ProgramStatus.State, kind: ProgramStatus.Kind? = nil,
    app: String? = "claude-code", message: String? = nil
  ) -> Input {
    .terminal(ProgramStatus(state: state, kind: kind, app: app, message: message))
  }

  private func play(
    _ scene: String, on tab: WorkspaceTab = .alone(cwd: "/tmp"), _ steps: [Step],
    file: StaticString = #filePath, line: UInt = #line
  ) {
    for (index, step) in steps.enumerated() {
      let now = Date(timeIntervalSince1970: step.at)
      switch step.input {
      case .hook(let report): tab.terminalBody!.applyReport(report, now: now)
      case .terminal(let status): tab.terminalBody!.applyProgramStatus(status, now: now)
      case .seesDone: tab.consumeDoneState()
      case .reset: tab.resetAgentState()
      }
      let report = tab.terminalBody!.agentReport
      XCTAssertEqual(tab.agentState, step.state, "\(scene) \(index)", file: file, line: line)
      XCTAssertEqual(
        report?.message?.text, step.shows, "\(scene) \(index)", file: file, line: line)
      XCTAssertEqual(
        report?.stateChangedAt, step.state.map { _ in Date(timeIntervalSince1970: step.since) },
        "\(scene) \(index)", file: file, line: line)
    }
  }

  func testAWaitLastsFromItsScreenUntilItsAnswer() {
    play(
      "承認待ちは、親の会話の終わり・別の作業の完了・遅れて届く Notification では消えず、承認で working に戻る",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, state: "waiting", shows: Self.approval),
        Step(input: Self.hook("done"), state: "waiting", shows: Self.approval),
        Step(input: Self.hook("working"), state: "waiting", shows: Self.approval),
        Step(input: Self.notification, state: "waiting", shows: Self.approval),
        Step(input: Self.terminal(.working), state: "working"),
        Step(
          input: Self.hook("done", message: AgentMessage(text: "完了")), state: "done", shows: "完了"),
        Step(input: Self.terminal(.idle), state: "done", shows: "完了"),
      ])
    play(
      "拒否すると idle になる",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, at: 1, state: "waiting", since: 1, shows: Self.approval),
        Step(input: Self.terminal(.idle), at: 2, state: "idle", since: 2),
      ])
    play(
      "質問の間は質問文を示し、後ろに並んだ承認に移ると、待ちの開始時刻を変えずに承認の文言になる",
      [
        Step(
          input: Self.hook("waiting", message: AgentMessage(text: Self.question, source: "tool")),
          state: "waiting", shows: Self.question),
        Step(
          input: Self.terminal(.blocked, kind: .question, message: "Claude has a question"),
          at: 1, state: "waiting", shows: Self.question),
        Step(input: Self.approvalOpens, at: 2, state: "waiting", shows: Self.approval),
      ])
  }

  func testAWaitReportedBeforeANotificationButReceivedAfterItIsNotApplied() {
    play(
      "hook の報告が遅れて読まれ、承認待ちの通知の後に並んでも、承認の文言は消えない",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, at: 2, state: "waiting", since: 2, shows: Self.approval),
        Step(input: Self.hook("waiting"), at: 1, state: "waiting", since: 2, shows: Self.approval),
      ])
    for message in [nil, AgentMessage(text: Self.question, source: "tool")] {
      play(
        "hook の報告が遅れて読まれ、拒否の通知の後に並んでも、終わった待ちに戻らない",
        [
          Step(input: Self.hook("working"), state: "working"),
          Step(input: Self.approvalOpens, at: 2, state: "waiting", since: 2, shows: Self.approval),
          Step(input: Self.terminal(.idle), at: 3, state: "idle", since: 3),
          Step(input: Self.hook("waiting", message: message), at: 1, state: "idle", since: 3),
          Step(
            input: Self.hook("waiting", message: message), at: 4, state: "waiting", since: 4,
            shows: message?.text),
        ])
    }
  }

  func testOnlyTheNotificationThatCrossedAnAnswerIsDiscarded() {
    let latestCrossing = 1.43
    let earliestNextWait = 6.14
    play(
      "承認とすれ違った Notification は、完了を見た後でも捨て、次の確認の Notification では waiting にする",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, state: "waiting", shows: Self.approval),
        Step(input: Self.terminal(.working), state: "working"),
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.hook("done"), state: "done"),
        Step(input: .seesDone, state: "idle"),
        Step(input: Self.notification, at: latestCrossing, state: "idle"),
        Step(
          input: Self.notification, at: earliestNextWait, state: "waiting",
          since: earliestNextWait, shows: Self.notificationText),
      ])
    play(
      "承認の後に最初に届いた報告が次の確認の Notification であっても waiting にする",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, state: "waiting", shows: Self.approval),
        Step(input: Self.terminal(.working), state: "working"),
        Step(
          input: Self.notification, at: earliestNextWait, state: "waiting",
          since: earliestNextWait, shows: Self.notificationText),
      ])
  }

  func testAWaitEndsWhenTheConversationOrTheUserStartsOver() {
    for (scene, restart, state) in [
      ("会話が始め直される", Self.hook("idle"), "idle"),
      ("会話が終わる", Self.hook("clear"), nil),
      ("別の CLI に替わる", Self.hook("working", agent: "codex"), "working"),
    ] {
      play(
        "\(scene)と待ちは終わり、次の報告から反映する",
        [
          Step(input: Self.hook("working"), state: "working"),
          Step(input: Self.approvalOpens, state: "waiting", shows: Self.approval),
          Step(input: restart, state: state),
          Step(input: Self.hook("done"), state: "done"),
        ])
    }
    play(
      "利用者がリセットすると待ちは終わり、次の報告から反映する",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, state: "waiting", shows: Self.approval),
        Step(input: .reset, state: "idle", shows: Self.approval),
        Step(input: Self.hook("working"), state: "working"),
      ])
  }

  func testOnlyTheConversationStatusOfTheTabsOwnClaudeIsUsed() {
    for (scene, tab) in [
      ("素のタブ", WorkspaceTab.alone(cwd: "/tmp")),
      (
        "再開したタブ",
        liveUnreportedTab(session: AgentSession(command: "claude", sessionId: "resume-1"))
      ),
    ] {
      play(
        "\(scene)では、最初の hook の報告が届くまで通知を使わない", on: tab,
        [
          Step(input: Self.terminal(.blocked), state: nil),
          Step(input: Self.terminal(.clear, app: nil), state: nil),
          Step(input: Self.hook("idle"), state: "idle"),
          Step(input: Self.approvalOpens, state: "waiting", shows: Self.approval),
        ])
    }
    play(
      "別のプログラムの通知は使わない",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.terminal(.blocked, app: "terraform"), state: "working"),
        Step(input: Self.approvalOpens, state: "waiting", shows: Self.approval),
        Step(
          input: Self.terminal(.working, app: "terraform"), state: "waiting", shows: Self.approval),
      ])
    for (agent, app) in [("codex", "codex"), ("agy", "antigravity")] {
      play(
        "\(agent) の通知は使わない",
        [
          Step(input: Self.hook("working", agent: agent), state: "working"),
          Step(input: Self.terminal(.blocked, kind: .permission, app: app), state: "working"),
        ])
    }
  }
}
