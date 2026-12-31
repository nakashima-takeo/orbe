import Foundation
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class HeldRequestsTests: OrbeTestCase {
  private enum Input {
    case raise(AgentRequestReport.Request)
    case notice(ProgramStatus.State, String? = nil)
    case hook(String)
    case commandEnd
    case show
  }

  private typealias Shown = [String: RaisedRequest.Display]

  private static let main = "0B5E4C3A-0000-4000-8000-000000000001"
  private static let one = "0B5E4C3A-0000-4000-8000-000000000002"
  private static let two = "0B5E4C3A-0000-4000-8000-000000000003"

  private static func asks(_ command: String) -> Input {
    .notice(.blocked, "approve Bash: \(command)")
  }

  private static func subagent(
    _ id: String, _ subject: String?, toolName: String = "Bash"
  ) -> Input {
    .raise(.raised(id, toolName: toolName, subject: subject, subagentId: "a-1"))
  }

  private func apply(_ input: Input, to body: TerminalTabBody, at now: Date = Date()) {
    switch input {
    case .raise(let request): body.raise(request, now: now)
    case .notice(let state, let message):
      body.applyProgramStatus(
        ProgramStatus(state: state, app: state == .clear ? nil : "claude-code", message: message),
        now: now)
    case .hook(let state):
      body.applyReport(AgentHookReport(agent: "claude", state: state, sessionId: "s-1"), now: now)
    case .commandEnd: body.applyCommandEnd(now: now)
    case .show: _ = body.showHeldRequests()
    }
  }

  private func shown(in body: TerminalTabBody) -> Shown {
    Dictionary(uniqueKeysWithValues: body.agent.raised.requests.map { ($0.id, $0.display) })
  }

  @discardableResult
  private func play(
    _ scene: String, _ inputs: [Input], leaves: Shown, file: StaticString = #filePath,
    line: UInt = #line
  ) -> TerminalTabBody {
    let body = WorkspaceTab.alone(cwd: "/tmp").terminalBody!
    body.holdsRequests = { true }
    apply(.hook("working"), to: body)
    apply(.notice(.working), to: body)
    for input in inputs { apply(input, to: body) }
    XCTAssertEqual(shown(in: body), leaves, scene, file: file, line: line)
    return body
  }

  func testOnlyARequestThatMayAlreadyBeOnTheScreenStartsAsShown() {
    let mcp = "mcp__db__query"
    play("作業中に始まった", [Self.subagent(Self.one, "ls")], leaves: [Self.one: .held])
    play(
      "待ちの文言と一致する", [Self.asks("ls"), Self.subagent(Self.one, "ls")],
      leaves: [Self.one: .shown])
    play(
      "長いコマンドの文言は、置き換わる",
      [.notice(.blocked, "permission prompt"), Self.subagent(Self.one, "ls")],
      leaves: [Self.one: .shown])
    play(
      "比べる対象が無い",
      [.notice(.blocked, "approve \(mcp)"), Self.subagent(Self.one, nil, toolName: mcp)],
      leaves: [Self.one: .shown])
    for other in ["approve Bash: pwd", "approve plan", "answer: ls (a · b)"] {
      play(
        "主会話の確認の文言: \(other)", [.notice(.blocked, other), Self.subagent(Self.one, "ls")],
        leaves: [Self.one: .held])
    }
    play(
      "主会話の確認が、すでに並んでいる",
      [
        .notice(.blocked, "permission prompt"), .raise(.raised(Self.main, subject: "ls")),
        Self.subagent(Self.one, "ls"),
      ], leaves: [Self.main: .shown, Self.one: .held])
  }

  func testARequestThatIsNotHeldIsKnownFromTheNoticeOfClaude() throws {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let body = try XCTUnwrap(tab.terminalBody)
    var ended: [String] = []
    var notices = 0
    tab.onEvent = {
      switch $0 {
      case .requestsEnded(let requests): ended += requests.map(\.id)
      case .needsAttention: notices += 1
      default: break
      }
    }
    apply(.hook("working"), to: body)
    apply(.notice(.working), to: body)
    apply(Self.subagent(Self.one, "ls"), to: body)
    XCTAssertEqual(ended, [Self.one], "フックを待たせたままにする")
    XCTAssertEqual(shown(in: body), [:])
    XCTAssertEqual(body.agentState, "working")
    XCTAssertEqual(notices, 0)

    apply(Self.asks("ls"), to: body)
    XCTAssertEqual(body.agentState, "waiting")
    XCTAssertNotNil(body.agent.uncoveredSince, "claude の通知から行を出さない")
    XCTAssertEqual(notices, 1)
  }

  func testARequestIsNotHeldWhileClaudeDoesNotNotifyTheTerminal() throws {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let body = try XCTUnwrap(tab.terminalBody)
    body.holdsRequests = { true }
    var ended: [String] = []
    tab.onEvent = { if case .requestsEnded(let requests) = $0 { ended += requests.map(\.id) } }
    apply(.hook("working"), to: body)
    apply(Self.subagent(Self.one, "ls"), to: body)
    XCTAssertEqual(ended, [Self.one], "画面に出した後の終わりを知れない")
    XCTAssertEqual(shown(in: body), [:])
    XCTAssertEqual(body.agentState, "working")
  }

  func testAHeldRequestIsNotEndedByTheProgressOfTheMainConversation() {
    for input in [
      Input.notice(.working), .notice(.idle), .notice(.error), .hook("working"), .hook("done"),
      Self.asks("pwd"),
    ] {
      play(
        "\(input)", [Self.subagent(Self.one, "ls"), input, .notice(.working)],
        leaves: [Self.one: .held])
    }
    for input in [Input.notice(.done), .notice(.clear), .commandEnd, .hook("clear")] {
      play("\(input)", [Self.subagent(Self.one, "ls"), input], leaves: [:])
    }
  }

  func testTheEndOfTheToolsEndsOnlyTheEarlierRequestsOfTheSubagentThatAreNotOnTheScreen() throws {
    let start = Date(timeIntervalSince1970: 1_000)
    func raise(_ id: String, _ subagentId: String?, after seconds: TimeInterval) -> Input {
      .raise(.raised(id, subject: id, subagentId: subagentId, at: start + seconds))
    }
    let (next, other) = (UUID().uuidString, UUID().uuidString)
    let body = play(
      "2 つのサブエージェントと主会話",
      [
        raise(Self.one, "a-1", after: 0), .show, raise(Self.two, "a-1", after: 1),
        raise(other, "a-2", after: 1), Self.asks(Self.main), raise(Self.main, nil, after: 2),
        raise(next, "a-1", after: 10),
      ],
      leaves: [
        Self.one: .appearing, Self.two: .held, other: .held, Self.main: .shown, next: .held,
      ])
    let slot = body.agentSlot
    body.endTools(of: "a-1", at: start + 5)
    XCTAssertEqual(shown(in: body), [other: .held, Self.main: .shown, next: .held])
    XCTAssertEqual(body.agentSlot, slot, "エージェントの状態には使わない")

    let foreground = play(
      "主会話が終わりを待つサブエージェント", [Self.asks("ls"), Self.subagent(Self.one, "ls")],
      leaves: [Self.one: .shown])
    foreground.endTools(of: "a-1")
    XCTAssertEqual(shown(in: foreground), [Self.one: .shown], "画面に出た確認の終わりは、通知で知る")
  }

  func testTheNoticeOfClaudeTellsWhichRequestAppeared() {
    let held = [Self.subagent(Self.one, "ls"), Self.subagent(Self.two, "pwd")]
    let appearing: Shown = [Self.one: .appearing, Self.two: .appearing]
    play("待つのをやめさせた", held + [.show], leaves: appearing)
    play(
      "文言が一致するもの", held + [.show, Self.asks("pwd")],
      leaves: [Self.one: .appearing, Self.two: .shown])
    play(
      "見分けられなければ、先に始まったもの", held + [.show, .notice(.blocked, "permission prompt")],
      leaves: [Self.one: .shown, Self.two: .appearing])
    play(
      "別の確認の文言", held + [.show, Self.asks("date")], leaves: appearing)
    play(
      "Orbe が動いていない間に、画面に出た", held + [Self.asks("ls")],
      leaves: [Self.one: .shown, Self.two: .held])
    play("画面に出ないまま、先へ進んだ", held + [.show, .notice(.working)], leaves: [:])
    play(
      "画面に出た後は、どの通知でも終わる",
      [Self.subagent(Self.one, "ls"), .show, Self.asks("ls"), .notice(.idle)], leaves: [:])
    play(
      "画面に出た後も、主会話の hook の報告では終わらない",
      [Self.subagent(Self.one, "ls"), .show, Self.asks("ls"), .hook("done")],
      leaves: [Self.one: .shown])
  }

  func testARequestBehindTheOneOnTheScreenAppearsNext() {
    let main: [Input] = [Self.asks("make"), .raise(.raised(Self.main, subject: "make"))]
    play(
      "主会話の確認の後ろに並ぶ", main + [Self.subagent(Self.one, "ls"), .show],
      leaves: [Self.main: .shown, Self.one: .appearing])
    play(
      "主会話の確認に答えた", main + [Self.subagent(Self.one, "ls"), .show, Self.asks("ls")],
      leaves: [Self.one: .shown])
    play(
      "待っている確認は、主会話の確認に答えても残る",
      main + [Self.subagent(Self.one, "ls"), .notice(.working)], leaves: [Self.one: .held])
    let foreground = [
      Self.asks("make"), Self.subagent(Self.one, "make"),
      Self.subagent(Self.two, nil, toolName: "mcp__db__query"),
    ]
    play(
      "主会話が終わりを待つサブエージェントの、後ろの確認", foreground,
      leaves: [Self.one: .shown, Self.two: .held])
    play(
      "前の確認に答えて、文言が替わった", foreground + [.notice(.blocked, "approve mcp__db__query")],
      leaves: [Self.two: .shown])
    play(
      "同じコマンドを求める主会話の確認に答えた",
      [
        Self.asks("ls"), .raise(.raised(Self.main, subject: "ls")),
        Self.subagent(Self.one, "ls"), Self.asks("pwd"),
      ], leaves: [Self.one: .held])
  }

  func testTheTabWaitsOnceFromTheStartUntilTheAnswer() throws {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let body = try XCTUnwrap(tab.terminalBody)
    body.holdsRequests = { true }
    var states: [String?] = []
    var notices = 0
    tab.onEvent = {
      switch $0 {
      case .agentState(let status, _): states.append(status?.state)
      case .needsAttention: notices += 1
      default: break
      }
    }
    let started = Date(timeIntervalSince1970: 1)
    apply(.hook("working"), to: body)
    apply(.notice(.working), to: body)
    apply(Self.subagent(Self.one, "ls\n-l"), to: body, at: started)
    XCTAssertEqual(shownMessage(of: tab), "ls")
    XCTAssertEqual(body.agentStatus?.stateChangedAt, started)
    XCTAssertEqual(body.agentSlot.report?.state, "working", "預ける状態は、エージェント自身のもの")
    XCTAssertEqual(body.agent.awaitedRequest?.id, Self.one)

    for input in [
      .notice(.working), .hook("done"), .show, Self.asks("ls -l"), .notice(.working),
    ] { apply(input, to: body) }
    XCTAssertEqual(states, ["working", "waiting", "working"])
    XCTAssertEqual(notices, 1)
  }

  func testARequestOnTheScreenComesBeforeTheHeldOnes() {
    let body = play(
      "主会話の確認と同時に待つ",
      [
        Self.subagent(Self.one, "ls"), Self.subagent(Self.two, "pwd"), Self.asks("make"),
        .raise(.raised(Self.main, subject: "make")),
      ], leaves: [Self.one: .held, Self.two: .held, Self.main: .shown])
    XCTAssertEqual(body.agent.awaitedRequest?.id, Self.main)
    apply(.notice(.working), to: body)
    XCTAssertEqual(body.agent.awaitedRequest?.id, Self.one)
    XCTAssertNil(body.agent.uncoveredSince, "待ちに対応する確認がある")
    body.endRequest(Self.one, .answered)
    XCTAssertEqual(body.agent.awaitedRequest?.id, Self.two)
    XCTAssertEqual(body.agentState, "waiting")
    body.endRequest(Self.two, .answered)
    XCTAssertEqual(body.agentState, "working")
  }
}
