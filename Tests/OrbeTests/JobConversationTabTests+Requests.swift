import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
  private struct Phone {
    let receiver: RemoteStateReceiver
    let device: WireClient

    func answer(_ answer: RemoteRequestAnswer) throws -> RemoteAnswerOutcome {
      try device.reply(to: "answer_request", answer)
    }
  }

  private func connectPhone() throws -> Phone {
    let wire = ControlWire(target: nil, jobs: runner)
    ControlServer.shared.target = wc.session
    let receiver = try RemoteStateReceiver(sharingServerWith: wire)
    let mac = RemoteMac()
    mac.server.target = wc.session
    addTeardownBlock { @MainActor in
      receiver.close()
      wire.teardown()
      mac.stop()
    }
    return Phone(receiver: receiver, device: try mac.signIn(mac.register()))
  }

  private func requests(in phone: Phone) throws -> [RemoteRequest] {
    try phone.receiver.receive()
    try phone.receiver.watch()
    return phone.receiver.requests
  }

  func testADeviceAnswersAJobWithoutOpeningItsTab() throws {
    let phone = try connectPhone()
    let ask = try SessionControllerRequestTests.ask()
    let id = try start(
      ["name": "夜の点検"], steps: [JobRunnerTests.agent("a", ask + "\n!permission deploy")])
    let notice = try XCTUnwrap(awaitJobPill().jobNotice)
    pumpMain(
      until: { wc.session.openRequests.count == 2 }, timeout: 20, "質問と許可が並ばない")
    let owner = RemoteRequest.Job(
      workspaceId: wc.current.id, jobId: "job", name: "夜の点検", runId: id)
    for isOpen in [true, false] {
      if !isOpen { try closeTab(of: notice) }
      let rows = try requests(in: phone)
      XCTAssertEqual(rows.map(\.kind), ["question", "permission"], "タブが開いている: \(isOpen)")
      XCTAssertEqual(rows.map(\.job), [owner, owner])
      XCTAssertEqual(rows.map(\.tabId), [nil, nil])
      XCTAssertEqual(rows.map(\.agent), ["claude", "claude"])
      XCTAssertEqual(rows.map(\.answerable), [true, true])
    }
    let rows = try requests(in: phone)
    let contents: [RemoteRequestContent] = try rows.map {
      try phone.device.reply(to: "get_request", ["requestId": $0.requestId])
    }
    XCTAssertEqual(
      contents.map { $0.choices.map(\.optionId) }, [[], ["cli:allow", "cli:reject"]],
      "ジョブの会話は中断できない")

    let permission = RemoteRequestAnswer(requestId: rows[1].requestId, optionId: "cli:allow")
    XCTAssertEqual(try phone.answer(permission), .accepted)
    let question = RemoteRequestAnswer(
      requestId: rows[0].requestId, answers: [.init(questionId: "0", optionIds: ["0"])])
    XCTAssertEqual(try phone.answer(question), .accepted)
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
    XCTAssertEqual(try requests(in: phone), [])
  }

  func testARequestOfAStoppedJobIsClosed() throws {
    let phone = try connectPhone()
    let id = try start("!permission deploy")
    _ = try awaitJobPill()
    let request = try XCTUnwrap(requests(in: phone).first)
    try phone.receiver.assertFollows("ジョブの中止") {
      try runner.cancel(id)
      try awaitRun(id)
    }
    XCTAssertEqual(phone.receiver.requests, [])
    XCTAssertEqual(
      try phone.answer(RemoteRequestAnswer(requestId: request.requestId, optionId: "cli:allow")),
      .notDelivered(.closed))
  }

  func testAJobThatFailsInsteadOfWaitingIsNotListed() throws {
    let phone = try connectPhone()
    let id = try start(
      ["harness": ["interactionPolicy": "fail"]],
      steps: [JobRunnerTests.agent("a", "!permission deploy")])
    pumpMain(
      until: {
        wc.harnessHubRegistry.activeHubs.contains { !$0.inquiries.isEmpty }
          || runner.runs[id] == nil
      }, timeout: 20, "答えを待たない")
    XCTAssertEqual(try requests(in: phone), [])
    try awaitRun(id)
    XCTAssertTrue(phone.receiver.changes.allSatisfy { $0.requests.changed.isEmpty })
  }
}
