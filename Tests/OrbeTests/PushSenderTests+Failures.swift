import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PushSenderTests {
  private func awaitFailure(
    _ reason: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    push.awaitRecord(file: file, line: line) { $0.failure?.reason == reason }
  }

  private func awaitRetry(
    in delay: TimeInterval, file: StaticString = #filePath, line: UInt = #line
  ) {
    let clock = push.mac.clock
    pumpMain(
      until: {
        clock.scheduled.contains { abs($0.deadline - clock.timerNow - delay) < 0.001 }
      }, "\(delay) 秒後に送り直さない", file: file, line: line)
  }

  func testAFailedPushIsRetriedWithoutHoldingBackTheNextWait() throws {
    let (first, second, third) = (tabs[1], tabs[2], tabs[3])
    push.apple.willAnswer(.unreachable)
    setReportedState(first, "waiting", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(1).last), first.id)
    push.awaitRecord { $0.failure?.isKeyRejected == false }

    push.mac.clock.advance(by: 9)
    setReportedState(second, "waiting", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(2).last), second.id, "10 秒より前に送り直した")
    push.awaitRecord { $0.failure == nil }

    push.mac.clock.advance(by: 1)
    XCTAssertEqual(try tabId(of: push.sent(3).last), first.id)
    push.awaitRecord { $0.sent.count == 2 }

    push.apple.willAnswer(.unreachable)
    setReportedState(first, "working", command: "codex")
    setReportedState(first, "waiting", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(4).last), first.id)
    push.awaitRecord { $0.failure != nil }
    setReportedState(first, "working", command: "codex")
    push.mac.clock.advance(by: 10)
    setReportedState(third, "waiting", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(5).last), third.id, "解けた待ちを送り直した")
  }

  func testACompletionMarkedReadFromADeviceIsNotRetried() throws {
    let tab = tabs[1]
    push.mac.server.target = session
    let wire = try push.mac.signIn(phone)
    push.apple.willAnswer(.unreachable)
    setReportedState(tab, "done")
    XCTAssertEqual(try tabId(of: push.sent(1).last), tab.id)
    push.awaitRecord { $0.failure != nil }

    let completion = try XCTUnwrap(tab.agentStatus)
    let reply: MarkReadReply = try wire.reply(
      to: "mark_read",
      MarkReadRequest(tabId: tab.id, stateChangedAt: RemoteTimestamp(completion.stateChangedAt)))
    XCTAssertEqual(reply, MarkReadReply(outcome: .read))
    push.mac.clock.advance(by: 10)
    setReportedState(tabs[2], "done")
    XCTAssertEqual(try tabId(of: push.sent(2).last), tabs[2].id, "既読にした完了を送り直した")

    setReportedState(tab, "working")
    setReportedState(tab, "done")
    XCTAssertEqual(try tabId(of: push.sent(3).last), tab.id, "次の完了を送らない")
  }

  func testTheDelayBetweenRetriesDoublesUpToFiveMinutes() throws {
    let delays: [TimeInterval] = [10, 20, 40, 80, 160, 300, 300]
    push.apple.willAnswer(.status(429, "r0"))
    setReportedState(tabs[1], "waiting", command: "codex")
    awaitFailure("r0")
    for (index, delay) in delays.enumerated() {
      awaitRetry(in: delay)
      push.apple.willAnswer(.status(429, "r\(index + 1)"))
      push.mac.clock.advance(by: delay)
      awaitFailure("r\(index + 1)")
      XCTAssertEqual(push.apple.sent.count, index + 2)
    }
  }

  func testAppleBeingDownIsRetriedAfterFifteenMinutes() throws {
    push.apple.willAnswer(.status(503, "ServiceUnavailable"))
    setReportedState(tabs[1], "waiting", command: "codex")
    awaitFailure("ServiceUnavailable")
    awaitRetry(in: 15 * 60)
    push.mac.clock.advance(by: 15 * 60)
    XCTAssertEqual(push.sent(2).count, 2)
    push.awaitRecord { $0.failure == nil && $0.sent.count == 1 }
  }

  func testARejectedKeyStopsPushingUntilTheKeyIsReplacedOrTheAppComesBack() throws {
    push.apple.willAnswer(.status(403, "InvalidProviderToken"))
    setReportedState(tabs[1], "waiting", command: "codex")
    push.awaitRecord { $0.failure?.isKeyRejected == true }
    setReportedState(tabs[2], "waiting", command: "codex")
    pumpMain(until: { session.attention.list.count == 2 }, "一覧に載らない")
    push.apple.willAnswer(.status(200), .status(200), .status(403, "InvalidProviderToken"))
    try push.keys.importKey(from: PushKeyTests.keyFile("AuthKey_ZZ99ZZ99ZZ.p8"))
    XCTAssertEqual(
      try push.sent(3).map { try $0.keyId() }, ["AB12CD34EF", "ZZ99ZZ99ZZ", "ZZ99ZZ99ZZ"],
      "拒否された鍵で送り続けた")
    push.awaitRecord { $0.failure == nil && $0.sent.count == 2 }

    setReportedState(tabs[3], "waiting", command: "codex")
    push.awaitRecord { $0.failure?.isKeyRejected == true }
    try push.connect(phone)
    XCTAssertEqual(try tabId(of: push.sent(5).last), tabs[3].id)
    push.awaitRecord { $0.failure == nil }
  }

  func testAnExpiredTokenIsRenewedOnlyOnce() throws {
    let expired = APNsFake.Answer.status(403, "ExpiredProviderToken")
    push.apple.willAnswer(expired)
    setReportedState(tabs[1], "waiting", command: "codex")
    var tokens = push.sent(2).map { $0.header("authorization") }
    XCTAssertNotEqual(tokens[0], tokens[1])
    push.awaitRecord { $0.sent.count == 1 && $0.failure == nil }

    setReportedState(tabs[2], "waiting", command: "codex")
    tokens = push.sent(3).map { $0.header("authorization") }
    XCTAssertEqual(tokens[1], tokens[2], "通知のたびに、トークンを作り直した")
    push.awaitRecord { $0.sent.count == 2 }
    push.mac.clock.advance(by: 50 * 60)
    push.apple.willAnswer(expired, expired)
    setReportedState(tabs[3], "waiting", command: "codex")
    tokens = push.sent(5).map { $0.header("authorization") }
    XCTAssertNotEqual(tokens[2], tokens[3], "50 分たったトークンを使い続けた")
    awaitFailure("ExpiredProviderToken")
    XCTAssertEqual(push.push?.failure?.isKeyRejected, true)
  }

  func testAnInvalidDestinationIsForgottenUntilTheAppSendsItAgain() throws {
    push.apple.willAnswer(.status(410, "Unregistered", since: RemoteMac.date - 1))
    setReportedState(tabs[1], "waiting", command: "codex")
    awaitFailure("Unregistered")
    XCTAssertNotNil(push.push?.destination, "宛先を受け取るより前の知らせで、宛先を消した")

    push.apple.willAnswer(.status(410, "Unregistered", since: RemoteMac.date + 1))
    awaitRetry(in: 10)
    push.mac.clock.advance(by: 10)
    push.awaitRecord { $0.destination == nil }
    XCTAssertEqual(push.mac.access.devices.count, 1, "登録まで消した")
    XCTAssertEqual(push.push?.failure?.reason, "Unregistered")

    try push.connect(phone, token: "d4e5")
    XCTAssertEqual(push.sent(3).last?.request.url?.lastPathComponent, "d4e5")
    push.awaitRecord { $0.failure == nil && $0.sent.count == 1 }
  }

  func testAnAnswerAboutAReplacedDestinationLeavesTheNewOne() throws {
    let gate = AsyncGate()
    push.apple.willAnswer(.status(400, "BadDeviceToken"), after: gate)
    setReportedState(tabs[1], "waiting", command: "codex")
    pumpMain(until: { gate.hasEntered }, "送らない")
    try push.connect(phone, token: "d4e5")
    gate.release()
    XCTAssertEqual(push.sent(2).last?.request.url?.lastPathComponent, "d4e5")
    push.awaitRecord { $0.destination?.token == "d4e5" && $0.sent.count == 1 }
  }

  func testAnUndeliverableNoticeIsNotRetried() throws {
    push.apple.willAnswer(.status(400, "BadCollapseId"))
    setReportedState(tabs[1], "waiting", command: "codex")
    awaitFailure("BadCollapseId")
    XCTAssertEqual(push.push?.sent.count, 1)
    setReportedState(tabs[2], "waiting", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(2).last), tabs[2].id)
  }

  func testAppleAnswersAreToldApart() {
    let destinationInvalid = { APNsResult.destinationInvalid(reason: $0, since: nil) }
    let expected: [Int: [String: (String) -> APNsResult]] = [
      200: ["": { _ in .sent }],
      400: [
        "BadDeviceToken": destinationInvalid, "DeviceTokenNotForTopic": destinationInvalid,
        "TopicDisallowed": APNsResult.keyRejected, "PayloadEmpty": APNsResult.undeliverable,
        "IdleTimeout": APNsResult.retry,
      ],
      403: [
        "ExpiredProviderToken": APNsResult.tokenExpired, "Forbidden": APNsResult.keyRejected,
        "BadEnvironmentKeyIdInToken": APNsResult.keyRejected,
      ],
      410: ["Unregistered": destinationInvalid, "ExpiredToken": destinationInvalid],
      413: ["PayloadTooLarge": APNsResult.undeliverable],
      429: ["TooManyRequests": APNsResult.retry],
      500: ["InternalServerError": APNsResult.serverFailed],
      503: ["Shutdown": APNsResult.serverFailed],
    ]
    for (status, results) in expected {
      for (reason, result) in results {
        let body = Data(#"{"reason":"\#(reason)"}"#.utf8)
        XCTAssertEqual(APNsResult(status: status, body: body), result(reason))
      }
    }
    XCTAssertEqual(APNsResult(status: 502, body: Data()), .serverFailed(reason: "HTTP 502"))
  }
}
