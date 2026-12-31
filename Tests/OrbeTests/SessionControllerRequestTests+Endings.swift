import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SessionControllerRequestTests {
  private func assertFollows(
    _ operation: String, endsAs outcome: RemoteAnswerOutcome, _ id: String,
    file: StaticString = #filePath, line: UInt = #line, _ perform: () throws -> Void
  ) throws {
    XCTAssertEqual(
      try rows().map(\.requestId).contains(id), true, operation, file: file, line: line)
    try receiver.assertFollows(operation, file: file, line: line) {
      try perform()
      pumpMain(
        until: { !session.openRequests.contains { $0.id == id } }, timeout: Support.timeout,
        "\(operation): 待ちから外れない", file: file, line: line)
    }
    XCTAssertFalse(
      receiver.requests.contains { $0.requestId == id }, operation, file: file, line: line)
    XCTAssertEqual(try choose("cli:allow", for: id), outcome, operation, file: file, line: line)
  }

  func testARequestAnsweredOnTheMacIsAlreadyAnswered() throws {
    let (_, answered) = try converse("!permission first")
    let first = answered.inquiries[0].id
    try assertFollows("Mac で答える", endsAs: .alreadyAnswered, first) {
      try answered.answer(inquiryId: first, with: .permission(optionId: "reject"))
    }
    Support.waitForOutcomes(in: answered, atLeast: 1)
    XCTAssertEqual(Support.messages(in: answered, sessionId: "s1"), "permission: reject")

    let (_, interrupted) = try converse("!permission second")
    try assertFollows(
      "Mac で中断する", endsAs: .alreadyAnswered, interrupted.inquiries[0].id
    ) { _ = interrupted.interrupt() }

    let (_, allowed) = try converse("!permission third")
    try assertFollows("承認方針を替える", endsAs: .alreadyAnswered, allowed.inquiries[0].id) {
      let result = try Support.awaitMain { await allowed.setApprovalPolicy(.never) }
      XCTAssertEqual(result, .switched(.never))
    }
  }

  func testARequestTheAgentLeavesIsNotDelivered() throws {
    let ready = TestScratch.caseDir.appendingPathComponent("withdraw").path
    let (_, withdrawn) = try converse("!permission-cancel \(ready) deploy")
    try assertFollows(
      "許可の要求の取り消し", endsAs: .notDelivered(.agentEnded), withdrawn.inquiries[0].id
    ) { XCTAssertTrue(FileManager.default.createFile(atPath: ready, contents: nil)) }

    for (operation, ending) in [("エージェントの異常終了", "!crash 1"), ("子の会話の失敗", "!stop refusal")] {
      let script = "\(try Self.ask())\n!permission gate\n\(ending)"
      let isChild = ending != "!crash 1"
      let (_, hub) = try converse(
        isChild ? Support.toolLine("Agent", ["cli": "codex", "prompt": script]) : script,
        waitingFor: 2)
      let gate = try XCTUnwrap(hub.inquiries.first(where: \.isPermission)).id
      let question = try XCTUnwrap(hub.inquiries.first { !$0.isPermission }).id
      let row = try XCTUnwrap(rows().first { $0.requestId == question })
      XCTAssertEqual(row.agent, isChild ? "codex" : "claude")
      XCTAssertEqual(row.heading, "どちらの案で進めますか 理由も教えてください")
      try assertFollows(operation, endsAs: .notDelivered(.agentEnded), question) {
        XCTAssertEqual(try choose("cli:allow", for: gate), .accepted)
      }
    }
  }

  func testAnIdFromBeforeReconnectingNeverReachesTheNextRequest() throws {
    let (tab, hub) = try converse("!permission first")
    let body = try XCTUnwrap(tab.harnessBody)
    let old = hub.inquiries[0].id
    try assertFollows("タブを閉じる", endsAs: .notDelivered(.closed), old) {
      session.closeTab(tab, origin: .gesture)
    }

    let restored = try XCTUnwrap(
      session.restoreDormantHarnessTab(
        cwd: body.cwd, conversationId: body.conversationId, intoWorkspaceAt: 0)
    ).tab
    session.select(restored)
    let reopened = try self.hub(of: restored)
    reopened.submitHuman("!permission second")
    pumpMain(until: { !reopened.inquiries.isEmpty }, timeout: Support.timeout, "答えを待たない")
    XCTAssertEqual(try choose("cli:allow", for: old), .notDelivered(.closed))

    let waiting = reopened.inquiries.map(\.id)
    XCTAssertEqual(try rows().map(\.requestId), waiting)
    try reopenOrbe()
    XCTAssertEqual(try choose("cli:allow", for: old), .notDelivered(.notFound))
    XCTAssertEqual(try choose("cli:allow", for: waiting[0]), .notDelivered(.notFound))
  }

  func testAnInputSentNowLeavesTheRequestWaiting() throws {
    let (tab, hub) = try converse("!permission first", "!await-steer")
    let answered = hub.inquiries[0].id
    try Support.queueAndSendNow("!say 読んだ", in: hub)
    XCTAssertEqual(try rows().map(\.requestId), [answered])
    XCTAssertEqual(try choose("cli:allow", for: answered), .accepted)
    pumpMain(until: { said("読んだ", in: hub) }, timeout: Support.timeout, "答えた後に発言が届かない")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    hub.submitHuman("!permission second")
    pumpMain(until: { !hub.inquiries.isEmpty }, timeout: Support.timeout, "答えを待たない")
    let interrupted = hub.inquiries[0].id
    try Support.queueAndSendNow("届いていない指示", in: hub)
    XCTAssertEqual(try rows().map(\.requestId), [interrupted])
    try receiver.assertFollows("中断") {
      XCTAssertEqual(try choose("interrupt", for: interrupted), .accepted)
    }
    XCTAssertEqual(receiver.requests, [])
    XCTAssertEqual(try choose("cli:allow", for: interrupted), .alreadyAnswered)
    XCTAssertEqual(tab.harnessBody?.stash.items.map(\.text), ["届いていない指示"])
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "ターンが終わらない")
  }

  func testInterruptingEndsTheTurnAndEveryRequestOfTheConversation() throws {
    let child = try Support.toolLine(
      "Agent", ["cli": "codex", "prompt": "!permission child\n!say child"])
    let (tab, hub) = try converse(Self.ask(), child, "!permission root", waitingFor: 3)
    hub.submitHuman("届いていない指示")
    let ids = hub.inquiries.map(\.id)
    XCTAssertEqual(try rows().count, 3)

    try receiver.assertFollows("中断") {
      XCTAssertEqual(try choose("interrupt", for: ids[0]), .accepted)
    }

    XCTAssertEqual(receiver.requests, [])
    XCTAssertEqual(try choose("interrupt", for: ids[0]), .accepted, "送り直し")
    for id in ids.dropFirst() {
      XCTAssertEqual(try choose("cli:allow", for: id), .alreadyAnswered)
    }
    XCTAssertEqual(tab.harnessBody?.stash.items.map(\.text), ["届いていない指示"])
    pumpMain(
      until: { !hub.hasRunningTurn && hub.sessions.allSatisfy { !$0.state.isActiveExecution } },
      timeout: Support.timeout, "ターンが終わらない")

    hub.submitHuman("!say next")
    pumpMain(until: { said("next", in: hub) }, timeout: Support.timeout, "次の指示が届かない")
  }
}
