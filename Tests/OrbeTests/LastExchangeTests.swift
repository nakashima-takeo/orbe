import OrbeSessionLog
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class LastExchangeTests: OrbeTestCase {
  private enum Step {
    case prompt(turn: String?, String)
    case response(turn: String?, String)
    case turn(String)
    case notice(ProgramStatus.State)
  }

  private static let first = Step.prompt(turn: "1", "a")
  private static let added = Step.prompt(turn: "1", "b")
  private static let next = Step.prompt(turn: "2", "c")

  private func report(_ step: Step) -> ExchangeReport? {
    switch step {
    case .prompt(let turn, let text):
      hook("working", turnId: turn, prompt: text)
    case .response(let turn, let text):
      hook("done", turnId: turn, response: text)
    case .turn(let turn):
      hook("working", turnId: turn)
    case .notice(let state):
      ExchangeReport(
        ProgramStatus(state: state, app: "claude-code"),
        appliedTo: .live(
          session: AgentSession(command: "claude", sessionId: "s-1"), report: nil))
    }
  }

  private func hook(
    _ state: String, turnId: String?, prompt: String? = nil, response: String? = nil
  ) -> ExchangeReport? {
    ExchangeReport(
      AgentHookReport(
        agent: "claude", state: state, sessionId: "s-1", turnId: turnId, prompt: prompt,
        response: response))
  }

  private func exchange(after steps: [Step]) -> LastExchange {
    var exchange = LastExchange()
    for step in steps {
      if let report = report(step) { exchange.apply(report.content) }
    }
    return exchange
  }

  private func check(
    _ name: String, _ steps: [Step], isAnswer: Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(
      exchange(after: steps).relation == .answer, isAnswer, name, file: file, line: line)
  }

  func testAResponseThatFollowsThePromptIsItsAnswer() {
    let (first, next) = (Self.first, Self.next)
    check("普通の指示", [first, .response(turn: "1", "ra"), .notice(.done)], isAnswer: true)
    check(
      "中断した後の指示に、作業を残して答えた",
      [first, .notice(.idle), next, .response(turn: "2", "rc"), .notice(.working)], isAnswer: true)
    check("中断が知らされなかった", [first, next, .response(turn: "2", "rc")], isAnswer: true)
    check(
      "失敗した後の指示に、作業を残して答えた",
      [first, .notice(.error), next, .response(turn: "2", "rc"), .notice(.working)],
      isAnswer: true)
    check(
      "失敗して、前の応答が残った",
      [
        .prompt(turn: "0", "z"), .response(turn: "0", "rz"), .notice(.done), first,
        .notice(.error),
      ], isAnswer: false)
    check(
      "同じ指示が 2 回届いた", [first, first, .response(turn: "1", "ra"), .notice(.working)],
      isAnswer: true)
    check("応答だけが届いた", [.response(turn: "1", "ra"), .notice(.done)], isAnswer: false)
    check(
      "ターンの ID が無い",
      [.prompt(turn: nil, "a"), .prompt(turn: nil, "b"), .response(turn: nil, "r")],
      isAnswer: true)
  }

  func testAPromptAddedToTheRunningTurnIsAnsweredOnceItIsKnownToBeTakenUp() {
    let (first, added, next) = (Self.first, Self.added, Self.next)
    let answeredFirst: [Step] = [first, added, .response(turn: "1", "ra")]
    check("実行中のターンで取り込んだ", answeredFirst + [.notice(.done)], isAnswer: true)
    check("取り込んだか、まだ分からない", answeredFirst, isAnswer: false)
    check(
      "取り込んで、作業の終わりを待っている", answeredFirst + [.notice(.working)], isAnswer: false)
    check("次のターンで答えた", answeredFirst + [.response(turn: "2", "rb")], isAnswer: true)
    check(
      "次のターンで、作業を残して答えた",
      answeredFirst + [.turn("2"), .response(turn: "2", "rb"), .notice(.working)], isAnswer: true)
    check(
      "完了が知らされないまま、次の指示に答えた",
      answeredFirst + [next, .response(turn: "2", "rc")], isAnswer: true)
    check(
      "次のターンで、また足した",
      answeredFirst + [.turn("2"), next, .response(turn: "2", "rb")], isAnswer: false)
    check("次のターンに回って、失敗した", answeredFirst + [.notice(.error)], isAnswer: false)
    check(
      "完了の通知が、応答より先に並んだ",
      [first, added, .notice(.done), .response(turn: "1", "rb")], isAnswer: true)
    check(
      "作業の完了で始まったターンに足した",
      [first, .response(turn: "1", "ra"), .turn("2"), next, .response(turn: "2", "r")],
      isAnswer: false)
    check(
      "足した後に中断した", [first, added, .notice(.idle), next, .response(turn: "2", "rc")],
      isAnswer: true)
  }

  func testReportsDeliveredAgainEndInTheSameExchange() {
    let steps: [Step] = [
      Self.first, Self.added, .response(turn: "1", "ra"), .turn("2"), .response(turn: "2", "rb"),
      .notice(.done), .prompt(turn: "3", "c"), .turn("3"), .prompt(turn: "3", "d"),
      .response(turn: "3", "rd"), .notice(.done),
    ]
    for end in 1...steps.count {
      let once = exchange(after: Array(steps[..<end]))
      for start in 0..<end {
        let again = exchange(after: Array(steps[..<end] + steps[start..<end]))

        XCTAssertEqual(again.prompt, once.prompt, "\(start)..<\(end)")
        XCTAssertEqual(again.response, once.response, "\(start)..<\(end)")
        XCTAssertEqual(
          again.relation == .answer, once.relation == .answer, "\(start)..<\(end)")
      }
    }
  }

  func testTheLastPromptAndResponseAreKept() {
    let kept = exchange(after: [
      Self.first, .response(turn: "1", "ra"), .notice(.done), Self.next, .turn("2"),
    ])

    XCTAssertEqual(kept.prompt, Passage("c"))
    XCTAssertEqual(kept.response, Passage("ra"))
    XCTAssertEqual(kept.relation, .earlier)
  }

  func testOnlyAReportThatCarriesSomethingAboutAConversationIsUsed() throws {
    XCTAssertNil(hook("working", turnId: nil), "前の版の報告")
    XCTAssertNil(
      ExchangeReport(AgentHookReport(agent: "claude", state: "working", prompt: "a")),
      "会話の ID が無い")
    let codex = AgentSlot.live(
      session: AgentSession(command: "codex", sessionId: "c-1"), report: nil)
    let done = ProgramStatus(state: .done, app: "claude-code")
    XCTAssertNil(ExchangeReport(done, appliedTo: codex), "別の CLI の通知")
    XCTAssertNil(ExchangeReport(done, appliedTo: .none))
    XCTAssertNil(report(.notice(.working)))
    XCTAssertNil(report(.notice(.blocked)))
    XCTAssertEqual(
      report(.notice(.done))?.conversation, .init(command: "claude", sessionId: "s-1"))
  }
}
