import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
  func testAJobIsPushedForEachOfItsRequestsWithItsRun() throws {
    let push = try PushFixture(wc.session)
    addTeardownBlock { @MainActor in push.stop() }
    let phone = try push.register()
    let ask = try SessionControllerRequestTests.ask()
    let id = try start(
      ["name": "夜の点検"], steps: [JobRunnerTests.agent("a", ask + "\n!permission deploy")])
    pumpMain(
      until: { wc.session.openRequests.count == 2 }, timeout: 20, "質問と許可が並ばない")
    let requests = wc.session.openRequests.map(\.id)
    let wait = try XCTUnwrap(runner.conversationWaits.first)

    let first = try XCTUnwrap(push.sent(1).last)
    let message = try first.message()
    XCTAssertEqual(
      message.aps,
      PushPresentation(body: "ジョブが確認を待っています", sound: "default", interruptionLevel: .timeSensitive)
    )
    XCTAssertEqual(message.orbe.kind, "job_waiting")
    XCTAssertEqual(message.orbe.runId, id)
    XCTAssertNil(message.orbe.tabId)
    XCTAssertEqual(message.orbe.requestId, requests[0])
    XCTAssertEqual(
      first.header("apns-collapse-id"),
      "\(message.orbe.macId.bytes.base64URL)-j\(wait.conversation.uuidString)")
    XCTAssertEqual(
      try first.details(for: phone),
      PushDetails(
        macName: "書斎の Mac", workspace: wc.current.name, agent: "claude",
        job: PushDetails.Job(jobId: "job", name: "夜の点検"),
        heading: "どちらの案で進めますか 理由も教えてください"))
    XCTAssertFalse(String(bytes: first.body, encoding: .utf8)?.contains("夜の点検") ?? true)

    let hub = try XCTUnwrap(runner.conversationsAwaitingAnswers.first).hub
    try hub.answer(inquiryId: requests[0], with: .question(answers: ["案 A"]))
    XCTAssertEqual(try push.sent(2).last?.message().orbe.requestId, requests[1])
    XCTAssertEqual(try push.sent(2).last?.details(for: phone).heading, "deploy")
    wc.openConversation(of: wait)
    XCTAssertEqual(
      wc.session.pushNotices.map(\.isWatched), [true], "見ている会話の確認待ちを、見ていないとみなした")
    try hub.answer(inquiryId: requests[1], with: .permission(optionId: "allow"))
    try awaitRun(id)
  }

  func testAJobThatDoesNotNotifyItsWaitsIsNotPushed() throws {
    let id = try start(["notify": "none"], steps: [JobRunnerTests.agent("a", "!permission x")])
    pumpMain(
      until: { wc.attentionStore.listRows.count == 1 }, timeout: 20, "確認待ちが一覧に載らない")
    XCTAssertEqual(wc.session.pushNotices.map(\.id), [])
    try runner.cancel(id)
    try awaitRun(id)
  }
}
