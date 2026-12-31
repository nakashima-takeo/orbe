import OrbeTerminalWire
import XCTest

@testable import Orbe

extension TerminalTabTests {
  enum Input {
    case hook(AgentHookReport)
    case terminal(ProgramStatus)
    case commandEnd
    case seesDone
    case reset
  }

  struct Step {
    let input: Input
    var at: TimeInterval = 0
    let state: String?
    var since: TimeInterval = 0
    var shows: String?
  }

  static let approval = "approve Bash: rm -rf build"
  private static let question = "赤と青どちらが好きですか"
  private static let notificationText = "Claude needs your permission"

  private static let notification = hook(
    "waiting", message: AgentMessage(text: notificationText, source: "notification"))
  static let approvalOpens = terminal(.blocked, kind: .permission, message: approval)

  static func hook(
    _ state: String, agent: String = "claude", message: AgentMessage? = nil
  ) -> Input {
    .hook(AgentHookReport(agent: agent, state: state, message: message))
  }

  static func terminal(
    _ state: ProgramStatus.State, kind: ProgramStatus.Kind? = nil,
    app: String? = "claude-code", message: String? = nil
  ) -> Input {
    .terminal(ProgramStatus(state: state, kind: kind, app: app, message: message))
  }

  func play(
    _ scene: String, on tab: WorkspaceTab = .alone(cwd: "/tmp"), _ steps: [Step],
    file: StaticString = #filePath, line: UInt = #line
  ) {
    for (index, step) in steps.enumerated() {
      let now = Date(timeIntervalSince1970: step.at)
      switch step.input {
      case .hook(let report): tab.terminalBody!.applyReport(report, now: now)
      case .terminal(let status): tab.terminalBody!.applyProgramStatus(status, now: now)
      case .commandEnd: tab.terminalBody!.applyCommandEnd(now: now)
      case .seesDone: tab.consumeDoneState()
      case .reset: tab.resetAgentState()
      }
      let report = tab.terminalBody!.agentReport
      XCTAssertEqual(tab.agentState, step.state, "\(scene) \(index)", file: file, line: line)
      XCTAssertEqual(
        shownMessage(of: tab), step.shows, "\(scene) \(index)", file: file, line: line)
      XCTAssertEqual(
        report?.stateChangedAt, step.state.map { _ in Date(timeIntervalSince1970: step.since) },
        "\(scene) \(index)", file: file, line: line)
    }
  }

  func testAWaitLastsFromItsScreenUntilItsAnswer() {
    play(
      "承認待ちは、親の会話の終わり・別の作業の完了・遅れて届く Notification・別の claude の始まりでは消えず、承認で working に戻る",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, state: "waiting", shows: Self.approval),
        Step(input: Self.hook("done"), state: "waiting", shows: Self.approval),
        Step(input: Self.hook("working"), state: "waiting", shows: Self.approval),
        Step(input: Self.notification, state: "waiting", shows: Self.approval),
        Step(input: Self.hook("idle"), state: "waiting", shows: Self.approval),
        Step(input: Self.terminal(.working), state: "working"),
        Step(input: Self.hook("done", message: AgentMessage(text: "完了")), state: "working"),
        Step(input: Self.terminal(.done), state: "done", shows: "完了"),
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
    for (end, state) in [(ProgramStatus.State.idle, "idle"), (.working, "working")] {
      for message in [nil, AgentMessage(text: Self.question, source: "tool")] {
        play(
          "hook の報告が遅れて読まれ、待ちの終わりの通知（\(end)）の後に並んでも、終わった待ちに戻らない",
          [
            Step(input: Self.hook("working"), state: "working"),
            Step(
              input: Self.approvalOpens, at: 2, state: "waiting", since: 2, shows: Self.approval),
            Step(input: Self.terminal(end), at: 3, state: state, since: 3),
            Step(input: Self.hook("waiting", message: message), at: 1, state: state, since: 3),
            Step(
              input: Self.hook("waiting", message: message), at: 4, state: "waiting", since: 4,
              shows: message?.text),
          ])
      }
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
        Step(input: Self.hook("done"), state: "working"),
        Step(input: Self.terminal(.done), state: "done"),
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
        "\(scene)では、最初の hook の報告が届くまで、通知だけでは状態を作らない", on: tab,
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
  }

  func testTheTerminalAloneDecidesTheStateOfCodexAndAgy() {
    for (agent, app) in [("codex", "codex"), ("agy", "antigravity")] {
      let working = Self.terminal(.working, app: app)
      let idle = Self.terminal(.idle, app: app)
      let approvalOpens = Self.terminal(
        .blocked, kind: .permission, app: app, message: Self.approval)
      play(
        "\(agent) は、hook の報告が何を伝えても、通知のとおりの状態になる",
        [
          Step(input: working, state: nil),
          Step(input: idle, at: 1, state: "idle", since: 1),
          Step(input: working, at: 2, state: "working", since: 2),
          Step(input: Self.hook("waiting", agent: agent), at: 3, state: "working", since: 2),
          Step(input: approvalOpens, at: 4, state: "waiting", since: 4, shows: Self.approval),
          Step(
            input: Self.hook("working", agent: agent), at: 5, state: "waiting", since: 4,
            shows: Self.approval),
          Step(input: working, at: 6, state: "working", since: 6),
          Step(input: approvalOpens, at: 7, state: "waiting", since: 7, shows: Self.approval),
          Step(input: idle, at: 8, state: "idle", since: 8),
          Step(input: Self.hook("done", agent: agent), at: 9, state: "idle", since: 8),
        ])
      play(
        "\(agent) のタブをリセットしても、状態を動かすのは次の通知だけ",
        [
          Step(input: idle, state: "idle"),
          Step(input: approvalOpens, state: "waiting", shows: Self.approval),
          Step(input: .reset, state: "idle", shows: Self.approval),
          Step(input: Self.hook("waiting", agent: agent), state: "idle", shows: Self.approval),
          Step(input: working, state: "working"),
        ])
      play(
        "\(agent) の状態は、外部エディタを開いて閉じても続き、シェルに戻ると消え、fg で戻すと送り直された状態から続く",
        [
          Step(input: idle, state: "idle"),
          Step(input: working, at: 1, state: "working", since: 1),
          Step(input: Self.terminal(.clear, app: nil), at: 2, state: "working", since: 1),
          Step(input: approvalOpens, at: 3, state: "waiting", since: 3, shows: Self.approval),
          Step(
            input: Self.terminal(.clear, app: nil), at: 4, state: "waiting", since: 3,
            shows: Self.approval),
          Step(input: .commandEnd, at: 5, state: nil),
          Step(input: working, at: 6, state: "working", since: 6),
        ])
      play(
        "\(agent) の通知が届かない間は、hook の報告が状態を決める",
        [
          Step(input: Self.hook("working", agent: agent), state: "working"),
          Step(
            input: Self.hook("waiting", agent: agent, message: AgentMessage(text: Self.question)),
            state: "waiting", shows: Self.question),
          Step(
            input: Self.hook("done", agent: agent, message: AgentMessage(text: "完了")),
            state: "done", shows: "完了"),
          Step(input: Self.terminal(.done, app: app), at: 1, state: "done", shows: "完了"),
          Step(input: Self.hook("working", agent: agent), at: 2, state: "done", shows: "完了"),
        ])
    }
  }

  func testCodexAndAgyShowTheWholeTextTheirHooksCarried() {
    let firstLine = "1 行目だけ"
    let reply = "1 行目だけ\n応答の続き"
    let nextQuestion = "緑と黄どちらが好きですか"
    let failure = "ターンが失敗しました"
    let working = Self.terminal(.working, app: "codex")
    let approvalOpens = Self.terminal(
      .blocked, kind: .permission, app: "codex", message: Self.approval)
    func questionOpens(_ message: String) -> Input {
      Self.terminal(.blocked, kind: .question, app: "codex", message: message)
    }
    func hook(_ state: String, _ text: String? = nil) -> Input {
      Self.hook(state, agent: "codex", message: text.map { AgentMessage(text: $0) })
    }
    play(
      "質問の待ちだけが hook の質問文を示し、答えた質問の文言は次の質問に残らない",
      [
        Step(input: Self.terminal(.idle, app: "codex"), state: "idle"),
        Step(input: working, state: "working"),
        Step(input: hook("waiting", Self.question), state: "working"),
        Step(input: questionOpens("赤と青"), state: "waiting", shows: Self.question),
        Step(input: approvalOpens, state: "waiting", shows: Self.approval),
        Step(input: working, state: "working"),
        Step(input: hook("working"), state: "working"),
        Step(input: questionOpens(nextQuestion), state: "waiting", shows: nextQuestion),
      ])
    play(
      "最初に届いた通知が質問の待ちでも、先に届いていた hook の質問文を示す",
      [
        Step(input: hook("waiting", Self.question), state: "waiting", shows: Self.question),
        Step(input: questionOpens("赤と青"), state: "waiting", shows: Self.question),
      ])
    play(
      "完了は hook の応答文を示し、応答文の無いターンでは通知の文言も前の応答文も示さない",
      [
        Step(input: Self.terminal(.idle, app: "codex"), state: "idle"),
        Step(input: working, state: "working"),
        Step(input: hook("done", reply), state: "working"),
        Step(
          input: Self.terminal(.done, app: "codex", message: firstLine), state: "done",
          shows: reply),
        Step(input: approvalOpens, state: "waiting", shows: Self.approval),
        Step(input: Self.terminal(.done, app: "codex"), state: "done", shows: reply),
        Step(input: working, state: "working"),
        Step(input: Self.terminal(.done, app: "codex", message: firstLine), state: "done"),
      ])
    play(
      "失敗したターンは、完了と見分けられる文言になる",
      [
        Step(input: Self.terminal(.idle, app: "codex"), state: "idle"),
        Step(input: working, state: "working"),
        Step(input: Self.terminal(.error, app: "codex"), state: "done", shows: failure),
        Step(input: working, state: "working"),
        Step(
          input: Self.terminal(.error, app: "codex", message: "usage limit"), state: "done",
          shows: "\(failure): usage limit"),
      ])
  }

  func testACompletionSentAgainAfterItWasSeenIsNotANewOne() {
    let idle = Self.terminal(.idle, app: "antigravity")
    let completions: [(ProgramStatus.State, shows: String?)] = [
      (.done, nil), (.error, "ターンが失敗しました"),
    ]
    for (state, shows) in completions {
      let completion = Self.terminal(state, app: "antigravity")
      play(
        "見た \(state) は、送り直されても未読に戻らず、CLI が別の状態を通知した後なら新しい完了になる",
        [
          Step(input: idle, state: "idle"),
          Step(input: completion, at: 1, state: "done", since: 1, shows: shows),
          Step(input: .seesDone, state: "idle", since: 1, shows: shows),
          Step(
            input: Self.terminal(.clear, app: nil), at: 2, state: "idle", since: 1, shows: shows),
          Step(input: completion, at: 3, state: "idle", since: 1, shows: shows),
          Step(input: idle, at: 4, state: "idle", since: 1),
          Step(input: completion, at: 5, state: "done", since: 5, shows: shows),
        ])
    }
  }

  func testAReplySentBeforeTheCompletionButReceivedAfterItIsShown() {
    func reply(_ text: String) -> Input {
      Self.hook("done", agent: "codex", message: AgentMessage(text: text))
    }
    play(
      "hook の報告が遅れて読まれ、完了の通知の後に並んでも応答文を示し、完了の後に送られた応答文には替えない",
      [
        Step(input: Self.terminal(.idle, app: "codex"), state: "idle"),
        Step(input: Self.terminal(.working, app: "codex"), state: "working"),
        Step(input: Self.terminal(.done, app: "codex"), at: 2, state: "done", since: 2),
        Step(input: reply("応答"), at: 1, state: "done", since: 2, shows: "応答"),
        Step(input: reply("横の質問の応答"), at: 3, state: "done", since: 2, shows: "応答"),
      ])
    play(
      "失敗したターンでは、遅れて読まれた応答文が失敗の文言を置き換えない",
      [
        Step(input: Self.terminal(.idle, app: "codex"), state: "idle"),
        Step(input: Self.terminal(.working, app: "codex"), state: "working"),
        Step(
          input: Self.terminal(.error, app: "codex"), at: 2, state: "done", since: 2,
          shows: "ターンが失敗しました"),
        Step(input: reply("応答"), at: 1, state: "done", since: 2, shows: "ターンが失敗しました"),
      ])
  }
}
