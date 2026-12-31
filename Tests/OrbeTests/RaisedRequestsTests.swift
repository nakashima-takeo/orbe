import OrbeTerminalWire
import XCTest

@testable import Orbe

final class RaisedRequestsTests: OrbeTestCase {
  private enum Input {
    case raise(AgentRequestReport.Request)
    case hook(AgentHookReport)
    case notice(ProgramStatus.State, String? = nil, app: String? = "claude-code")
    case commandEnd
  }

  private struct Step {
    let input: Input
    let leaves: [String]
    let ends: [String: RequestEnding]

    init(_ input: Input, leaves: [String], ends: [String: RequestEnding] = [:]) {
      self.input = input
      self.leaves = leaves
      self.ends = ends
    }
  }

  private static let one = "0B5E4C3A-0000-4000-8000-000000000001"
  private static let two = "0B5E4C3A-0000-4000-8000-000000000002"

  private static func hook(
    _ state: String, sessionId: String = "s-1", toolName: String? = nil,
    message: AgentMessage? = nil
  ) -> Input {
    .hook(
      AgentHookReport(
        agent: "claude", state: state, sessionId: sessionId, message: message, toolName: toolName))
  }

  private static func asks(_ command: String) -> Input {
    .notice(.blocked, "approve Bash: \(command)")
  }

  private static func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }

  @discardableResult
  private func play(
    _ scene: String, _ steps: [Step], file: StaticString = #filePath, line: UInt = #line
  ) -> TerminalTabBody {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let body = tab.terminalBody!
    var ended: [RaisedRequests.Ended] = []
    tab.onEvent = { if case .requestsEnded(let new) = $0 { ended += new } }
    for (index, step) in steps.enumerated() {
      ended = []
      apply(step.input, to: body, at: Self.date(index))
      XCTAssertEqual(
        body.raisedRequests.requests.map(\.id), step.leaves, "\(scene) \(index)", file: file,
        line: line)
      XCTAssertEqual(
        Dictionary(uniqueKeysWithValues: ended.map { ($0.id, $0.ending) }), step.ends,
        "\(scene) \(index)", file: file, line: line)
    }
    return body
  }

  private func apply(_ input: Input, to body: TerminalTabBody, at now: Date) {
    switch input {
    case .raise(let request): body.raise(request, now: now)
    case .hook(let report): body.applyReport(report, now: now)
    case .notice(let state, let message, let app):
      body.applyProgramStatus(ProgramStatus(state: state, app: app, message: message), now: now)
    case .commandEnd: body.applyCommandEnd(now: now)
    }
  }

  func testParallelRequestsEndOneByOneAsTheScreenMovesToTheNext() {
    let starts = [
      Step(Self.hook("working"), leaves: []),
      Step(Self.asks("touch one.txt"), leaves: []),
      Step(.raise(.raised(Self.two, subject: "touch\n  two.txt")), leaves: [Self.two]),
      Step(.raise(.raised(Self.one, subject: "touch one\u{7}.txt")), leaves: [Self.two, Self.one]),
    ]
    play(
      "先頭に答えると、次の確認の文言に替わる",
      starts + [
        Step(Self.asks("touch two.txt"), leaves: [Self.two], ends: [Self.one: .answered]),
        Step(.notice(.working), leaves: [], ends: [Self.two: .answered]),
      ])
    play(
      "後ろの確認は、答えた後も通知が変わらない。1 つのツールについての報告は、ほかの確認を閉じない",
      starts + [
        Step(Self.hook("working", toolName: "AskUserQuestion"), leaves: [Self.two, Self.one]),
        Step(.notice(.idle), leaves: [], ends: [Self.one: .answered, Self.two: .answered]),
      ])
    play(
      "どの確認が終わったかを決められない文言では、閉じずに残す",
      starts + [
        Step(.notice(.blocked, "Claude needs your permission"), leaves: [Self.two, Self.one]),
        Step(Self.asks("touch two.txt"), leaves: [Self.two, Self.one]),
        Step(Self.asks("touch two.txt"), leaves: [Self.two, Self.one]),
        Step(.notice(.done), leaves: [], ends: [Self.one: .answered, Self.two: .answered]),
      ])
    play(
      "同じコマンドの確認が並ぶと、どちらに答えたかを文言では決められない",
      [
        Step(Self.asks("ls"), leaves: []),
        Step(.raise(.raised(Self.one, subject: "ls")), leaves: [Self.one]),
        Step(.raise(.raised(Self.two, subject: "ls")), leaves: [Self.one, Self.two]),
        Step(Self.asks("pwd"), leaves: [Self.one, Self.two]),
      ])
  }

  func testAQuestionEndsWhenTheScreenMovesToAPermission() {
    play(
      "通知の質問は、選択肢まで並べる",
      [
        Step(.notice(.blocked, "answer: 色は？ (赤 · 青)"), leaves: []),
        Step(
          .raise(.raised(Self.one, toolName: "AskUserQuestion", subject: "色は？")),
          leaves: [Self.one]),
        Step(.raise(.raised(Self.two, subject: "ls")), leaves: [Self.one, Self.two]),
        Step(Self.asks("ls"), leaves: [Self.two], ends: [Self.one: .answered]),
      ])
  }

  func testARequestThatIsAlreadyOverIsNotRaised() {
    let answered = AgentRequestReport.Request.raised(Self.one, at: Self.date(1))
    play(
      "確認が出る前に打った Enter で許可された",
      [
        Step(Self.asks("ls"), leaves: []), Step(.notice(.working), leaves: []),
        Step(.raise(answered), leaves: []),
      ])
    play(
      "すぐに Esc で中断された",
      [
        Step(Self.asks("ls"), leaves: []), Step(.notice(.idle), leaves: []),
        Step(.raise(answered), leaves: []),
      ])
    play(
      "終わりの通知の後に始まった確認は、通知では終わりを知れない",
      [
        Step(.notice(.idle), leaves: []),
        Step(.raise(answered), leaves: [Self.one]),
        Step(.notice(.working), leaves: [Self.one]),
        Step(Self.hook("working"), leaves: [], ends: [Self.one: .answered]),
      ])
  }

  func testTheSameStartIsRaisedOnlyOnce() {
    let request = AgentRequestReport.Request.raised(Self.one)
    play(
      "端末ホストは、同じ報告をもう一度渡すことがある",
      [
        Step(Self.asks("ls"), leaves: []), Step(.raise(request), leaves: [Self.one]),
        Step(.raise(request), leaves: [Self.one]),
      ])
  }

  func testTheClaudeOfTheTabDoesNotEndTheRequestsOfAnotherClaude() {
    for request in [
      AgentRequestReport.Request.raised(Self.one, sessionId: "s-2", isInTmux: true),
      .raised(Self.one, sessionId: "s-2", background: "/tmp"),
    ] {
      play(
        "タブの claude が作業中でも並び、その通知では終わらない: \(request)",
        [
          Step(.notice(.working), leaves: []), Step(.raise(request), leaves: [Self.one]),
          Step(Self.asks("ls"), leaves: [Self.one]),
          Step(.raise(.raised(Self.two, subject: "ls")), leaves: [Self.one, Self.two]),
          Step(.notice(.working), leaves: [Self.one], ends: [Self.two: .answered]),
          Step(Self.hook("done"), leaves: [Self.one]),
          Step(.notice(.clear, app: nil), leaves: [Self.one]),
          Step(.commandEnd, leaves: [Self.one]),
          Step(Self.hook("working", sessionId: "s-2", toolName: "Bash"), leaves: [Self.one]),
          Step(Self.hook("idle", sessionId: "s-2"), leaves: [Self.one]),
          Step(
            Self.hook("working", sessionId: "s-2"), leaves: [], ends: [Self.one: .answered]),
        ])
    }
  }

  func testLateReportsDoNotEndTheRequestOnTheScreen() {
    let late = AgentMessage(text: "Claude needs your permission", source: "notification")
    play(
      "前のターンの中断の報告と、確認の Notification が遅れて届く",
      [
        Step(Self.asks("ls"), leaves: []),
        Step(.raise(.raised(Self.one, subject: "ls")), leaves: [Self.one]),
        Step(Self.hook("idle"), leaves: [Self.one]),
        Step(Self.hook("waiting", message: late), leaves: [Self.one]),
        Step(.notice(.working, app: "codex"), leaves: [Self.one]),
        Step(.notice(.blocked, "approve Bash: ls"), leaves: [Self.one]),
      ])
  }

  func testAnEndedClaudeLeavesNoRequest() {
    let starts = [
      Step(Self.asks("ls"), leaves: []),
      Step(.raise(.raised(Self.one, subject: "ls")), leaves: [Self.one]),
    ]
    let endings: [(String, Input)] = [
      ("シェルに戻った", .commandEnd), ("名乗らない clear", .notice(.clear, app: nil)),
      ("会話の終わり", Self.hook("clear")),
    ]
    for (scene, input) in endings {
      play(scene, starts + [Step(input, leaves: [], ends: [Self.one: .agentEnded])])
    }
  }

  func testAReportThatBreaksTheRulesRaisesNothing() {
    for request in [
      AgentRequestReport.Request.raised("r-1"), .raised(sessionId: "--unsafe"),
      .raised(toolName: "\u{1b}"), .raised(background: "relative"),
    ] {
      play("\(request)", [Step(Self.asks("ls"), leaves: []), Step(.raise(request), leaves: [])])
    }
    let body = play("文字の無害化", [])
    body.raise(.raised(Self.one, toolName: "Ba\u{1b}sh", subject: "ls\u{7}", at: Self.date(9)))
    let raised = body.raisedRequests.requests.first
    XCTAssertEqual(raised?.report.toolName, "Bash")
    XCTAssertEqual(raised?.report.subject, "ls\u{7}")
    XCTAssertEqual(raised?.raisedAt, Self.date(9))
  }

  private func uncoveredSince(_ body: TerminalTabBody) throws -> Date? {
    body.raisedRequests.uncoveredSince(try XCTUnwrap(body.agentReport), during: body.agentRun)
  }

  func testAWaitInANoticeIsCoveredWhileARequestOfTheTabIsRaised() throws {
    let body = play(
      "確認の始まりが届かない待ち",
      [Step(Self.hook("working"), leaves: []), Step(Self.asks("ls"), leaves: [])])
    XCTAssertEqual(try uncoveredSince(body), Self.date(1))
    body.raise(.raised(Self.two, sessionId: "s-2", isInTmux: true), now: Self.date(2))
    XCTAssertEqual(try uncoveredSince(body), Self.date(1), "別の claude の確認")
    body.raise(.raised(Self.one, subject: "ls"), now: Self.date(3))
    XCTAssertNil(try uncoveredSince(body))
    apply(Self.asks("pwd"), to: body, at: Self.date(4))
    XCTAssertEqual(try uncoveredSince(body), Self.date(4), "確認が外れた時から数える")
  }

  func testAWaitThatStartsDuringTheWaitOfABackgroundSessionIsCountedFromItsOwnStart() throws {
    let body = play(
      "背景セッションの確認の間に、タブの claude が確認を出す",
      [
        Step(Self.hook("working"), leaves: []),
        Step(Self.hook("waiting", sessionId: "s-2"), leaves: []),
        Step(
          .raise(.raised(Self.one, sessionId: "s-2", background: "/tmp")), leaves: [Self.one]),
      ])
    XCTAssertNil(try uncoveredSince(body))
    for seconds in [9, 11] {
      apply(Self.asks("ls"), to: body, at: Self.date(seconds))
      XCTAssertEqual(try uncoveredSince(body), Self.date(9))
    }
  }

  func testTheNoticeOfAReopenedBackgroundConversationIsCoveredByItsRequest() throws {
    let cases: [(notice: String, request: AgentRequestReport.Request)] = [
      ("approve Bash: ls", .raised(Self.one, subject: "ls", background: "/tmp")),
      (
        "approve plan",
        .raised(Self.one, toolName: "ExitPlanMode", subject: "直す", background: "/tmp")
      ),
    ]
    for item in cases {
      let body = play(
        item.notice,
        [
          Step(Self.hook("working"), leaves: []), Step(.notice(.blocked, item.notice), leaves: []),
        ])
      XCTAssertNotNil(try uncoveredSince(body), item.notice)
      body.raise(item.request)
      XCTAssertNil(try uncoveredSince(body), item.notice)
      apply(.notice(.blocked, "approve Bash: pwd"), to: body, at: Self.date(9))
      XCTAssertNotNil(try uncoveredSince(body), "タブの claude の、別の待ち")
    }
  }

  func testAReportedWaitIsForTheRequestRaisedLast() {
    func waits(_ message: String, _ source: String) -> Input {
      Self.hook(
        "waiting", sessionId: "s-2", message: AgentMessage(text: message, source: source))
    }
    let first = Input.raise(.raised(Self.one, sessionId: "s-2", isInTmux: true))
    let second = Input.raise(.raised(Self.two, sessionId: "s-2", isInTmux: true))
    let next = play(
      "確認が終わった直後に、次の確認が始まる",
      [
        Step(first, leaves: [Self.one]),
        Step(Self.hook("working", sessionId: "s-2"), leaves: [], ends: [Self.one: .answered]),
        Step(second, leaves: [Self.two]),
        Step(waits("Claude needs your permission", "notification"), leaves: [Self.two]),
      ])
    XCTAssertEqual(next.awaitedRequest?.id, Self.two)
    let question = play(
      "Mac で許可した確認が残っている間に、質問が出る",
      [Step(first, leaves: [Self.one]), Step(waits("色は？", "tool"), leaves: [Self.one])])
    XCTAssertNil(question.awaitedRequest, "質問の始まりが届く前")
    apply(second, to: question, at: Self.date(2))
    XCTAssertEqual(question.awaitedRequest?.id, Self.two)
  }

  func testAReportedWaitStaysCoveredAfterItsRequestEnds() throws {
    func waits(_ message: String) -> Input {
      Self.hook(
        "waiting", sessionId: "s-2", message: AgentMessage(text: message, source: "notification"))
    }
    let body = play(
      "待ちの報告が、確認の始まりより先に届く",
      [
        Step(waits("1"), leaves: []),
        Step(
          .raise(.raised(Self.one, sessionId: "s-2", background: "/tmp")), leaves: [Self.one]),
      ])
    XCTAssertNil(try uncoveredSince(body))
    apply(Self.hook("working", sessionId: "s-2"), to: body, at: Self.date(10))
    XCTAssertEqual(body.raisedRequests.requests, [])
    apply(waits("2"), to: body, at: Self.date(12))
    XCTAssertNil(try uncoveredSince(body), "答えとすれ違った Notification")
    apply(waits("3"), to: body, at: Self.date(17))
    XCTAssertEqual(try uncoveredSince(body), Self.date(17), "次の待ち")
  }
}
