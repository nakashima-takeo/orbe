import Foundation
import OrbeRemoteWire
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PushSenderTests {
  private func terminal(_ index: Int) throws -> TerminalTabBody {
    setReportedState(tabs[index], "working")
    return try XCTUnwrap(tabs[index].terminalBody)
  }

  private func asks(_ command: String, in body: TerminalTabBody) {
    body.applyProgramStatus(
      ProgramStatus(state: .blocked, app: "claude-code", message: "approve Bash: \(command)"))
  }

  private func assertHeldBack(
    _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { session.attention.list.count == 1 }, "一覧に載らない", file: file, line: line)
    nextTurn()
    XCTAssertEqual(session.pushNotices.map(\.id), [], message, file: file, line: line)
  }

  private func assertNothingElseIsPushed(
    after count: Int, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    setReportedState(tabs[4], "waiting", command: "codex")
    XCTAssertEqual(
      try tabId(of: push.sent(count + 1, file: file, line: line).last), tabs[4].id,
      "余分に送った", file: file, line: line)
  }

  func testARequestIsPushedOnceThoughItStartsAfterTheWait() throws {
    let (body, id) = (try terminal(1), UUID().uuidString)
    asks("ls", in: body)
    assertHeldBack("確認の始まりが届く前に送ろうとする")
    body.raise(.raised(id, subject: "ls"))
    let sent = try XCTUnwrap(push.sent(1).last)
    XCTAssertEqual(try sent.message().orbe.requestId, id)
    XCTAssertEqual(try sent.details(for: phone).heading, "ls")
    push.awaitRecord { $0.sent == [id] }

    push.reopen()
    push.start()
    try push.connect(phone)
    clock.advance(by: 2)
    try assertNothingElseIsPushed(after: 1)
  }

  func testAWaitWithoutARequestIsPushedOnceItHasLastedTwoSeconds() throws {
    let body = try terminal(1)
    asks("ls", in: body)
    assertHeldBack("待ちが確定する前に送ろうとする")
    clock.advance(by: 2)
    let since = RemoteTimestamp(try XCTUnwrap(body.agentStatus).stateChangedAt).milliseconds
    XCTAssertEqual(
      try push.sent(1).last?.message().orbe.requestId, "tab-\(body.tabId)-\(since)")
  }

  func testTheNextRequestIsPushedWithItsOwnIdWhenTheFirstIsAnswered() throws {
    let body = try terminal(1)
    let (first, second) = (UUID().uuidString, UUID().uuidString)
    asks("ls", in: body)
    body.raise(.raised(first, subject: "ls"))
    body.raise(.raised(second, subject: "pwd"))
    XCTAssertEqual(try push.sent(1).last?.message().orbe.requestId, first)
    body.endRequest(first, .answered)
    XCTAssertEqual(try push.sent(2).last?.message().orbe.requestId, second)
    body.endRequest(second, .answered)
    assertHeldBack("答えた直後の待ちを送ろうとする")
    try assertNothingElseIsPushed(after: 2)
  }

  func testEachRequestOfASubagentIsPushedOnceAfterTheOneOnTheScreen() throws {
    session.acceptsDeviceAnswers = { true }
    let body = try terminal(1)
    let (main, first, second) = (UUID().uuidString, UUID().uuidString, UUID().uuidString)
    asks("make", in: body)
    body.raise(.raised(main, subject: "make"))
    XCTAssertEqual(try push.sent(1).last?.message().orbe.requestId, main)
    body.raise(.raised(first, subject: "ls", subagentId: "a-1"))
    body.raise(.raised(second, subject: "pwd", subagentId: "a-1"))
    body.applyProgramStatus(ProgramStatus(state: .working, app: "claude-code"))
    XCTAssertEqual(try push.sent(2).last?.message().orbe.requestId, first)
    session.showHeldRequests(in: tabs[1])
    asks("ls", in: body)
    asks("pwd", in: body)
    XCTAssertEqual(try push.sent(3).last?.message().orbe.requestId, second)
    try assertNothingElseIsPushed(after: 3)
  }

  func testARequestOfABackgroundSessionIsNotTakenForTheWaitOfTheTab() throws {
    let body = try terminal(1)
    let (first, second) = (UUID().uuidString, UUID().uuidString)
    for id in [UUID().uuidString, first] {
      body.raise(.raised(id, sessionId: "s-2", subject: "pwd", background: "/tmp"))
    }
    asks("ls", in: body)
    assertHeldBack("背景セッションの確認を、タブの待ちとして送ろうとする")
    body.raise(.raised(second, subject: "ls"))
    XCTAssertEqual(try push.sent(1).last?.message().orbe.requestId, second)
    body.endRequest(second, .answered)
    asks("pwd", in: body)
    XCTAssertEqual(
      try push.sent(2).last?.message().orbe.requestId, first, "開き直した会話の待ちを送らない")
  }

  func testARequestRaisedDuringTheWaitOfABackgroundSessionIsPushedOnce() throws {
    let body = try terminal(1)
    let (first, second) = (UUID().uuidString, UUID().uuidString)
    setReportedState(tabs[1], "waiting", at: Date() - 10, sessionId: "s-2")
    body.raise(.raised(first, sessionId: "s-2", subject: "pwd", background: "/tmp"))
    XCTAssertEqual(try push.sent(1).last?.message().orbe.requestId, first)
    asks("ls", in: body)
    assertHeldBack("背景セッションの待ちの始まりから数える")
    body.raise(.raised(second, subject: "ls"))
    XCTAssertEqual(try push.sent(2).last?.message().orbe.requestId, second)
  }

  func testAWaitOfCodexIsNotTakenForTheRequestOfAClaudeInTheBackground() throws {
    let body = try terminal(1)
    let id = UUID().uuidString
    setReportedState(tabs[1], "waiting", sessionId: "s-2")
    body.raise(.raised(id, sessionId: "s-2", subject: "pwd", background: "/tmp"))
    XCTAssertEqual(try push.sent(1).last?.message().orbe.requestId, id)
    body.applyProgramStatus(ProgramStatus(state: .blocked, app: "codex", message: "Run ls?"))
    XCTAssertEqual(try push.sent(2).last?.details(for: phone).agent, "codex")
  }

  func testAnotherSessionDoesNotHaveAnOpenRequestPushedAgain() throws {
    let body = try terminal(1)
    let id = UUID().uuidString
    let wait = AgentMessage(text: "Claude needs your permission", source: "notification")
    body.raise(.raised(id, sessionId: "s-2", subject: "pwd", background: "/tmp"))
    setReportedState(tabs[1], "waiting", message: wait, sessionId: "s-2")
    XCTAssertEqual(try push.sent(1).last?.message().orbe.requestId, id)
    push.awaitRecord { $0.sent == [id] }
    setReportedState(tabs[1], "working", sessionId: "s-3")
    pumpMain(until: { session.attention.list.count == 0 }, "一覧から消えない")
    nextTurn()
    setReportedState(tabs[1], "waiting", message: wait, sessionId: "s-2")
    try assertNothingElseIsPushed(after: 1)
  }

  func testAWaitInsideTmuxIsPushedWithItsRequest() throws {
    let body = try terminal(1)
    let (first, second) = (UUID().uuidString, UUID().uuidString)
    setReportedState(tabs[1], "waiting", sessionId: "s-1")
    assertHeldBack("確認の始まりが届く前に送ろうとする")
    body.raise(.raised(second, sessionId: "s-2", subject: "pwd", isInTmux: true))
    assertHeldBack("別の会話の確認を送ろうとする")
    body.raise(.raised(first, subject: "ls", isInTmux: true))
    XCTAssertEqual(try push.sent(1).last?.message().orbe.requestId, first)
    body.endRequest(first, .answered)
    assertHeldBack("答えた直後の待ちを送ろうとする")
    try assertNothingElseIsPushed(after: 1)
  }

  func testEachRequestInsideTmuxIsPushedOnce() throws {
    let body = try terminal(1)
    let (first, second, third) = (UUID().uuidString, UUID().uuidString, UUID().uuidString)
    setReportedState(tabs[1], "waiting", sessionId: "s-1")
    for id in [first, second] { body.raise(.raised(id, subject: "ls", isInTmux: true)) }
    XCTAssertEqual(try push.sent(1).last?.message().orbe.requestId, second)
    body.endRequest(second, .answered)
    XCTAssertEqual(
      try push.sent(2).last?.message().orbe.requestId, first, "同時に出た、もう一方の確認を送らない")
    body.raise(.raised(third, subject: "ls", isInTmux: true))
    XCTAssertEqual(try push.sent(3).last?.message().orbe.requestId, third)
    body.endRequest(third, .answered)
    try assertNothingElseIsPushed(after: 3)
  }
}
