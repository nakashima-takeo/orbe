import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension MacLinkTests {
  private func instruct(
    _ link: MacLink, _ text: String = "続けて", by deadline: ContinuousClock.Instant? = nil
  ) -> Attempt<SendInstructionReply, RequestFailure> {
    let request = SendInstructionRequest(tabId: 7, text: text, requestId: UUID())
    let deadline = deadline ?? link.makeDeadline()
    return Attempt { () async throws(RequestFailure) in
      try await link.instruct(request, by: deadline)
    }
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
    XCTAssertTrue(link.canQueueInstructions)
    let tabId = mac.target.tabId
    mac.target.startOptions = StartOptions(agents: [.init(id: "claude", isDefault: true)])
    mac.target.startSources = StartSources(newBranch: .init(id: "new"))
    mac.target.startOutcome = { StartConversationReply(outcome: .failed, message: "理由") }
    let start = StartConversationRequest(
      workspaceId: FakeControlTarget.workspaceId, agent: "claude", prompt: "直して",
      requestId: UUID(), source: "issue:7")
    let mark = MarkReadRequest(tabId: tabId, stateChangedAt: RemoteTimestamp(RemoteMac.date))
    let cancel = CancelInstructionRequest(
      tabId: tabId, instructionId: UUID(), requestId: UUID())

    let work = Attempt<Void, RequestFailure> { () async throws(RequestFailure) in
      let content = try await link.content(of: "r-1")
      XCTAssertEqual(content, RemoteRequestContent(requestId: "r-1", questions: [], choices: []))
      let outcome = try await link.answer(
        RemoteRequestAnswer(requestId: "r-1", optionId: "a"), by: link.makeDeadline())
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
      let started = try await link.start(start, by: link.makeDeadline())
      XCTAssertEqual(started, StartConversationReply(outcome: .failed, message: "理由"))
      let sent = try await link.startContent(of: start.requestId)
      XCTAssertEqual(sent, StartContent(prompt: "直して", source: "issue:7"))
      let cancelled = try await link.cancelStart(
        CancelStartRequest(startId: start.requestId, requestId: UUID()), by: link.makeDeadline())
      XCTAssertEqual(cancelled, CancelStartReply(outcome: .cancelled))
      let dismissed = try await link.dismissStart(start.requestId, by: link.makeDeadline())
      XCTAssertEqual(dismissed, DismissStartReply(outcome: .dismissed))
      let cancelledInstruction = try await link.cancelInstruction(
        cancel, by: link.makeDeadline())
      XCTAssertEqual(cancelledInstruction, CancelInstructionReply(outcome: .cancelled))
      let marked = try await link.markRead(mark)
      XCTAssertEqual(marked, MarkReadReply(outcome: .superseded))
    }
    try work.value()
    XCTAssertEqual(
      mac.target.startSourcesRequests,
      [StartSourcesRequest(workspaceId: FakeControlTarget.workspaceId, refresh: false)])
    XCTAssertEqual(mac.target.startRequests, [start])
    XCTAssertEqual(mac.target.cancelledStarts, [start.requestId])
    XCTAssertEqual(mac.target.cancellations, [cancel])
    XCTAssertEqual(mac.target.readMarks, [mark])
  }

  func testQueueingInstructionsNeedsItsVerbButConnectingDoesNot() throws {
    let phone = makePair().1
    for canQueue in [false, true] {
      let mac = try makeStandIn()
      mac.verbs = mac.verbs.filter { $0 != "cancel_instruction" }
      if canQueue { mac.verbs.append("cancel_instruction") }
      let link = phone.link(to: try mac.registered(macKey: PeerPublicKey(mac.key.publicKey)))
      link.resume()
      awaitStatus(.connected, of: link)
      XCTAssertEqual(link.canQueueInstructions, canQueue)
    }
  }

  func testAnInstructionWhoseReplyWasLostIsSentAgainAndRunsOnce() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    mac.server.disconnect(deviceKey: phone.publicKey)
    phone.awaitWaits([1, 15, 15])
    phone.clock.advance(by: 1)
    awaitStatus(.connected, of: link)
    gate.release()
    XCTAssertEqual(try sending.value(), SendInstructionReply(outcome: .sent))
    XCTAssertEqual(mac.target.instructions.count, 1)
  }

  func testLeavingTheFrontWhileConnectedEndsTheRequestInProgress() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    link.suspend()
    XCTAssertEqual(link.status, .connecting)
    XCTAssertEqual(try sending.failure(), .unreachable(.noResponse, wasSent: true))
  }

  func testLeavingTheFrontEndsEveryRequestAndNoneIsSentLater() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sent = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    mac.goAway()
    awaitStatus(.connecting, of: link)
    let unsent = instruct(link, "次へ")
    phone.awaitWaits([1, 15, 15, 15])
    link.suspend()
    XCTAssertEqual(try sent.failure(), .unreachable(.noResponse, wasSent: true))
    XCTAssertEqual(try unsent.failure(), .unreachable(.noResponse, wasSent: false))
    phone.awaitWaits([])
    phone.clock.advance(by: 3600)

    let reading = Attempt { () async throws(RequestFailure) in
      try await link.screenText(of: mac.target.tabId)
    }
    mac.comeBack()
    link.resume()
    XCTAssertEqual(try reading.value(), TabTerminalFake.visibleText)
    XCTAssertEqual(mac.target.instructions.count, 1)
  }

  private func assertNotSent<Value: Sendable>(
    _ request: @escaping @MainActor () async throws(RequestFailure) -> Value,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(
      try Attempt(request).failure(file: file, line: line),
      .unreachable(.noResponse, wasSent: false), file: file, line: line)
  }

  func testARequestIsNeverSentAfterTheDeadlineMadeWhenItWasAsked() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let deadline = link.makeDeadline()
    try phone.pass(15)
    try assertNotSent { () async throws(RequestFailure) in
      try await link.instruct(
        SendInstructionRequest(tabId: 7, text: "続けて", requestId: UUID()), by: deadline)
    }
    try assertNotSent { () async throws(RequestFailure) in
      try await link.answer(RemoteRequestAnswer(requestId: "r-1", optionId: "a"), by: deadline)
    }
    try assertNotSent { () async throws(RequestFailure) in
      try await link.start(
        StartConversationRequest(
          workspaceId: FakeControlTarget.workspaceId, agent: "claude", prompt: "直して",
          requestId: UUID()), by: deadline)
    }
    try assertNotSent { () async throws(RequestFailure) in
      try await link.cancelStart(
        CancelStartRequest(startId: UUID(), requestId: UUID()), by: deadline)
    }
    try assertNotSent { () async throws(RequestFailure) in
      try await link.dismissStart(UUID(), by: deadline)
    }
    try assertNotSent { () async throws(RequestFailure) in
      try await link.cancelInstruction(
        CancelInstructionRequest(tabId: 7, instructionId: UUID(), requestId: UUID()),
        by: deadline)
    }

    let asked = link.makeDeadline()
    try phone.pass(10)
    mac.goAway()
    phone.awaitWaits([1, 15])
    let waiting = instruct(link, by: asked)
    phone.awaitWaits([1, 5, 15])
    phone.clock.advance(by: 5)
    XCTAssertEqual(try waiting.failure(), .unreachable(.noResponse, wasSent: false))
    phone.awaitWaits([1, 10])
    mac.comeBack()
    link.resume()
    awaitStatus(.connected, of: link)
    XCTAssertEqual(mac.target.instructions.count, 0)
  }

  func testALinkEndsWhenTheMacWithholdsItsReceipts() throws {
    let phone = makePair().1
    let mac = try makeStandIn()
    let link = phone.link(to: try mac.registered(macKey: PeerPublicKey(mac.key.publicKey)))
    link.resume()
    awaitStatus(.connected, of: link)
    phone.awaitWaits([5])
    let asked = link.makeDeadline()
    try phone.pass(10)
    try mac.withholdReceipts {
      let sending = instruct(link, String(repeating: "あ", count: 100_000), by: asked)
      phone.awaitWaits([5, 5])
      phone.clock.advance(by: 5)
      XCTAssertEqual(try sending.failure(), .unreachable(.noResponse, wasSent: true))
    }
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 1)
    awaitStatus(.connected, of: link)
    phone.awaitWaits([5])

    try mac.withholdReceipts {
      let sending = instruct(link)
      phone.awaitWaits([10, 15])
      phone.clock.advance(by: 10)
      awaitStatus(.connecting, of: link)
      XCTAssertNil(sending.result, "期限の前に、指示が終わった")
    }
  }

  func testASentRequestWaitsPastItsDeadlineOnlyWhileTheLinkLasts() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    for isCut in [false, true] {
      let gate = hold(mac)
      let count = mac.target.instructions.count
      let sending = instruct(link)
      pumpMain(until: { gate.hasEntered }, "送られない")
      try phone.pass(60)
      XCTAssertNil(sending.result)
      if isCut {
        mac.server.disconnect(deviceKey: phone.publicKey)
        XCTAssertEqual(try sending.failure(), .unreachable(.noResponse, wasSent: true))
        gate.release()
        phone.awaitWaits([1, 15])
        phone.clock.advance(by: 1)
        awaitStatus(.connected, of: link)
      } else {
        gate.release()
        XCTAssertEqual(try sending.value(), SendInstructionReply(outcome: .sent))
      }
      XCTAssertEqual(mac.target.instructions.count, count + 1)
    }
  }

  func testAFailureTellsWhetherTheRequestMayHaveArrived() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sent = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    try phone.pass(5)
    mac.goAway()
    phone.awaitWaits([1, 10, 15])
    phone.clock.advance(by: 1)
    phone.awaitWaits([1, 9, 14])
    let unsent = instruct(link, "次へ")
    phone.awaitWaits([1, 9, 14, 15])
    phone.clock.advance(by: 9)
    XCTAssertEqual(try sent.failure(), .unreachable(.noResponse, wasSent: true))
    phone.awaitWaits([1, 5, 6])
    phone.clock.advance(by: 5)
    XCTAssertEqual(try unsent.failure(), .unreachable(.macUnreachable, wasSent: false))
  }

  func testARequestToAnUnreachableMacConnectsOnceAtOnce() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    mac.goAway()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(.noResponse), of: link)
    phone.awaitWaits([2])

    XCTAssertEqual(try instruct(link).failure(), .unreachable(.macUnreachable, wasSent: false))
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

    link.resume()
    _ = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    XCTAssertEqual(mac.connectionCount, 1, "閉じた接続がつなぎに行った")
  }

  func testUnregisteringWaitsForTheRepliesAndIsConfirmed() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let gate = hold(mac)
    let sending = instruct(link)
    pumpMain(until: { gate.hasEntered }, "送られない")
    let leaving = Attempt<Bool, Never> { await link.unregister() }
    phone.awaitWaits([5, 10, 15])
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
    let starting = Attempt { () async throws(RequestFailure) in
      try await link.start(request, by: link.makeDeadline())
    }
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
    phone.awaitWaits([5, 10, 15])
    phone.clock.advance(by: 10)
    XCTAssertFalse(try leaving.value())
    XCTAssertEqual(try sending.failure(), .cancelled)
    XCTAssertEqual(mac.access.devices.count, 1)

    let away = try phone.connect(to: mac)
    away.suspend()
    XCTAssertFalse(try Attempt<Bool, Never> { await away.unregister() }.value())
  }
}
