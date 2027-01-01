import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension QueuedInstructionTests {
  private func send(
    _ text: String, to id: Int = 1, queue: Bool? = true, as requestId: UUID = UUID()
  ) throws -> SendInstructionReply {
    try session.controlSendInstruction(
      SendInstructionRequest(tabId: id, text: text, requestId: requestId, queue: queue)
    ).ifInterrupted
  }

  private func cancel(_ id: UUID, in tab: Int) throws -> CancelInstructionReply.Outcome {
    try session.controlCancelInstruction(
      CancelInstructionRequest(tabId: tab, instructionId: id, requestId: UUID())
    ).outcome
  }

  private func assertRefuses(
    _ code: Int = -32000, _ message: String = "", line: UInt = #line, _ body: () throws -> Void
  ) {
    XCTAssertThrowsError(try body(), message, line: line) {
      XCTAssertEqual(($0 as? ControlError)?.code, code, message, line: line)
    }
  }

  func testAnInstructionToARunningAgentIsListedUntilItIsCancelledOrSent() throws {
    start([.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
    let wire = ControlWire(target: nil)
    ControlServer.shared.target = session
    defer { wire.teardown() }
    let receiver = try RemoteStateReceiver(sharingServerWith: wire)
    defer { receiver.close() }
    let (cancelled, kept) = (UUID(), UUID())
    let long = String(repeating: "長", count: 201)
    try deliver(Self.begins, to: 2)

    try receiver.assertFollows("予約") {
      XCTAssertEqual(try send("取り消す", to: 2, as: cancelled).outcome, .queued)
      XCTAssertEqual(try send(long, to: 2, as: kept).outcome, .queued)
    }
    XCTAssertEqual(
      receiver.tab(2)?.queuedInstructions,
      [
        RemoteState.QueuedInstruction(id: cancelled, text: "取り消す"),
        RemoteState.QueuedInstruction(id: kept, text: String(long.dropLast())),
      ])

    try receiver.assertFollows("取り消し") {
      XCTAssertEqual(try cancel(cancelled, in: 2), .cancelled)
    }
    XCTAssertEqual(receiver.tab(2)?.queuedInstructions?.map(\.id), [kept])
    XCTAssertEqual(try cancel(cancelled, in: 2), .notFound)
    XCTAssertEqual(try terminal(2).inputs, [])

    try receiver.assertFollows("送信") { try deliver(Self.completes, to: 2) }
    XCTAssertNil(receiver.tab(2)?.queuedInstructions)
    XCTAssertEqual(try terminal(2).inputs, [.text(long), enter])
    XCTAssertEqual(try cancel(kept, in: 2), .notFound)
    XCTAssertEqual(session.activeTab?.id, 1)
  }

  func testAnInstructionThatCannotBeQueuedIsRefused() throws {
    start()
    try deliver([Self.hook("working", nil)])
    assertRefuses(-32000, "会話の ID がまだ分からない") { _ = try send("次") }

    try deliver(Self.begins)
    let conversation = try conversation()
    assertRefuses(-32000, "予約を頼んでいない") { _ = try send("次", queue: nil) }
    try terminal().isCatchingUp = true
    assertRefuses(-32000, "つなぎ直し中") { _ = try send("次") }
    try terminal().isCatchingUp = false
    let folder = try workspacesFile().deletingLastPathComponent().path
    XCTAssertEqual(chmod(folder, 0o500), 0)
    assertRefuses(-32000, "保存できない") { _ = try send("次") }
    XCTAssertEqual(chmod(folder, 0o700), 0)
    XCTAssertEqual(queued(conversation), [])

    let texts = (1...10).map { "\($0) 件目" }
    for text in texts { XCTAssertEqual(try send(text).outcome, .queued) }
    XCTAssertEqual(
      try send("11 件目"),
      SendInstructionReply(
        outcome: .failed, message: "予約した指示が 10 件あります。送られるか取り消されると、追加できます。"))
    XCTAssertEqual(queued(conversation), texts)
  }

  func testAnInstructionToAStoppedAgentGoesBeforeTheRemainingOnes() throws {
    start()
    try deliver(Self.begins)
    XCTAssertEqual(try send("残り").outcome, .queued)
    try deliver([Self.hook("idle")])
    try deliver([.programStatus(Self.status(.idle), receivedAt: nil)])

    XCTAssertEqual(try send("新しい指示").outcome, .sent)
    XCTAssertEqual(try terminal().inputs, [.text("新しい指示"), enter])
    try deliver(Self.begins + Self.completes)
    XCTAssertEqual(try terminal().inputs, [.text("新しい指示"), enter, .text("残り"), enter])
  }

  func testTheQueueOfADormantAgentIsListedAndCancelledWithoutResumingIt() throws {
    let dormant = TabState.terminal(
      cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), id: 2)
    start([.terminal(cwd: "/tmp", id: 1), dormant])
    try queue("次", for: conversation())
    func listed() -> [RemoteState.QueuedInstruction]? {
      session.controlRemoteState().tabs.first { $0.tabId == 2 }?.queuedInstructions
    }

    let id = try XCTUnwrap(listed()?.first?.id)
    XCTAssertEqual(try cancel(id, in: 2), .cancelled)
    XCTAssertNil(listed())
    XCTAssertEqual(session.controlResolveTab(2)?.isDormant, true)
    assertRefuses(-32004) { _ = try cancel(id, in: 99) }
  }
}
