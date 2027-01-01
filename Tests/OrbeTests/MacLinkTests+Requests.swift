import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension MacLinkTests {
  private func instruct(
    _ link: MacLink, _ text: String = "続けて"
  ) -> Attempt<SendInstructionReply, RequestFailure> {
    let request = SendInstructionRequest(tabId: 7, text: text, requestId: UUID())
    return Attempt { () async throws(RequestFailure) in try await link.instruct(request) }
  }

  private func hold(_ mac: RemoteMac) -> AsyncGate {
    let gate = AsyncGate()
    mac.target.instructionOutcome = {
      _ = await gate.wait(resumeOnCancel: false)
      return SendInstructionReply(outcome: .sent)
    }
    addTeardownBlock { gate.release() }
    return gate
  }

  func testEveryRequestIsReadByTheMac() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    XCTAssertTrue(link.canStartFromSources)
    let tabId = mac.target.tabId
    mac.target.startOptions = StartOptions(agents: [.init(id: "claude", isDefault: true)])
    mac.target.startSources = StartSources(newBranch: .init(id: "new"))
    mac.target.startOutcome = { StartConversationReply(outcome: .failed, message: "理由") }
    let start = StartConversationRequest(
      workspaceId: FakeControlTarget.workspaceId, agent: "claude", prompt: "直して",
      requestId: UUID(), source: "issue:7")
    let mark = MarkReadRequest(tabId: tabId, stateChangedAt: RemoteTimestamp(RemoteMac.date))

    let work = Attempt<Void, RequestFailure> { () async throws(RequestFailure) in
      let content = try await link.content(of: "r-1")
      XCTAssertEqual(content, RemoteRequestContent(requestId: "r-1", questions: [], choices: []))
      let outcome = try await link.answer(RemoteRequestAnswer(requestId: "r-1", optionId: "a"))
      XCTAssertEqual(outcome, .accepted)
      let conversation = try await link.conversation(of: tabId)
      XCTAssertEqual(conversation, RemoteConversation(prompt: nil, response: nil))
      let text = try await link.screenText(of: tabId)
      XCTAssertEqual(text, TabTerminalFake.visibleText)
      let options = try await link.startOptions(in: FakeControlTarget.workspaceId)
      XCTAssertEqual(options, mac.target.startOptions)
      let sources = try await link.startSources(
        in: FakeControlTarget.workspaceId, refresh: false)
      XCTAssertEqual(sources, mac.target.startSources)
      let started = try await link.start(start)
      XCTAssertEqual(started, StartConversationReply(outcome: .failed, message: "理由"))
      let sent = try await link.startContent(of: start.requestId)
      XCTAssertEqual(sent, StartContent(prompt: "直して", source: "issue:7"))
      let cancelled = try await link.cancelStart(
        CancelStartRequest(startId: start.requestId, requestId: UUID()))
      XCTAssertEqual(cancelled, CancelStartReply(outcome: .cancelled))
      let dismissed = try await link.dismissStart(start.requestId)
      XCTAssertEqual(dismissed, DismissStartReply(outcome: .dismissed))
      let marked = try await link.markRead(mark)
      XCTAssertEqual(marked, MarkReadReply(outcome: .superseded))
    }
    try work.value()
    XCTAssertEqual(
      mac.target.startSourcesRequests,
      [StartSourcesRequest(workspaceId: FakeControlTarget.workspaceId, refresh: false)])
    XCTAssertEqual(mac.target.startRequests, [start])
    XCTAssertEqual(mac.target.cancelledStarts, [start.requestId])
    XCTAssertEqual(mac.target.readMarks, [mark])
  }

  func testAnInstructionWhoseReplyWasLostIsSentAgainAndRunsOnce() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    mac.server.disconnect(deviceKey: phone.deviceKey.publicKey)
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 1)
    awaitStatus(.connected, of: link)
    gate.release()
    XCTAssertEqual(try sending.value(), SendInstructionReply(outcome: .sent))
    XCTAssertEqual(mac.target.instructions.count, 1)
  }

  func testARequestWaitsForTheFrontAndIsNotTimedInTheBackground() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    link.suspend()
    let reading = Attempt { () async throws(RequestFailure) in
      try await link.screenText(of: mac.target.tabId)
    }
    pumpMain(until: { mac.connectionCount == 0 }, "接続が残る")
    XCTAssertEqual(link.status, .connecting)
    mac.goAway()
    link.resume()
    phone.awaitWaits([1, 15])
    link.suspend()
    phone.awaitWaits([])
    phone.clock.advance(by: 3600)

    mac.comeBack()
    link.resume()
    XCTAssertEqual(try reading.value(), TabTerminalFake.visibleText)
    gate.release()
    XCTAssertEqual(try sending.value(), SendInstructionReply(outcome: .sent))
    XCTAssertEqual(mac.target.instructions.count, 1)
  }

  func testAFailureTellsWhetherTheRequestMayHaveArrived() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sent = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    mac.goAway()
    awaitStatus(.connecting, of: link)
    let unsent = instruct(link, "次へ")
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    XCTAssertEqual(try sent.failure(), .unreachable(.noResponse, wasSent: true))
    XCTAssertEqual(try unsent.failure(), .unreachable(.noResponse, wasSent: false))
  }

  func testARequestToAnUnreachableMacConnectsOnceAtOnce() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    mac.goAway()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(.noResponse), of: link)
    phone.awaitWaits([2])

    XCTAssertEqual(try instruct(link).failure(), .unreachable(.noResponse, wasSent: false))
    phone.awaitWaits([2])
    mac.comeBack()
    XCTAssertEqual(try instruct(link).value(), SendInstructionReply(outcome: .sent))
    XCTAssertEqual(link.status, .connected)
    XCTAssertEqual(mac.target.instructions.count, 1, "失敗を返した指示が、後から実行された")
  }

  func testARefusalIsToldApartByItsReason() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    mac.target.domainFailure = ControlError(code: -32004, message: "tab not found")
    XCTAssertEqual(try instruct(link).failure(), .notFound)
    mac.target.domainFailure = ControlError(code: -32000, message: "agent busy")
    XCTAssertEqual(try instruct(link).failure(), .unavailable(message: "agent busy"))
    XCTAssertEqual(
      try instruct(link, " ").failure(),
      .refused(code: -32602, message: "invalid text: must not be blank"))
  }

  func testACancelledRequestStopsWaitingAndLeavesTheLinkInUse() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    sending.cancel()
    XCTAssertEqual(try sending.failure(), .cancelled)
    gate.release()
    XCTAssertEqual(try instruct(link).value(), SendInstructionReply(outcome: .sent))
    XCTAssertEqual(link.status, .connected)
  }

  func testAClosedLinkFailsWhatWaitsAndDoesNotConnectAgain() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    link.close()
    XCTAssertEqual(try sending.failure(), .cancelled)
    XCTAssertEqual(try instruct(link).failure(), .cancelled)
    pumpMain(until: { mac.connectionCount == 0 }, "接続が残る")

    let other = phone.link(to: link.mac)
    link.resume()
    other.resume()
    awaitStatus(.connected, of: other)
    XCTAssertEqual(mac.connectionCount, 1, "閉じた接続がつなぎに行った")
  }

  func testUnregisteringWaitsForTheRepliesAndIsConfirmed() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    let leaving = Attempt<Bool, Never> { await link.unregister() }
    phone.awaitWaits([10])
    gate.release()
    XCTAssertEqual(try sending.value(), SendInstructionReply(outcome: .sent))
    XCTAssertTrue(try leaving.value())
    XCTAssertEqual(mac.access.devices.count, 0)
  }

  func testUnregisteringDoesNotWaitForAConversationToStart() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = AsyncGate()
    mac.target.startOutcome = {
      _ = await gate.wait(resumeOnCancel: false)
      return StartConversationReply(outcome: .started, tabId: 1)
    }
    addTeardownBlock { gate.release() }
    let request = StartConversationRequest(
      workspaceId: UUID(), agent: "claude", prompt: "直して", requestId: UUID())
    let starting = Attempt { () async throws(RequestFailure) in try await link.start(request) }
    pumpMain(until: { gate.hasEntered }, "始まらない")
    XCTAssertTrue(try Attempt<Bool, Never> { await link.unregister() }.value())
    XCTAssertEqual(try starting.failure(), .cancelled)
  }

  func testUnregisteringEndsEvenIfItCannotBeConfirmed() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    let leaving = Attempt<Bool, Never> { await link.unregister() }
    phone.awaitWaits([10])
    phone.clock.advance(by: 10)
    XCTAssertFalse(try leaving.value())
    XCTAssertEqual(try sending.failure(), .cancelled)
    XCTAssertEqual(mac.access.devices.count, 1)

    let away = try phone.connect(to: mac)
    away.suspend()
    XCTAssertFalse(try Attempt<Bool, Never> { await away.unregister() }.value())
  }
}
