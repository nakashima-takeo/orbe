import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEffortTests {
  func testChangeDuringATurnIsSentOnceBeforeTheNextTurn() throws {
    let hub = try openConversation()
    let stream = try showStream(of: hub)
    try whileRunningTurn(in: hub) {
      try select("low", in: hub)
      XCTAssertEqual(stream.displayedEffort, .nextTurn("low"))
      XCTAssertEqual(sentEfforts(), [])
    }
    runTurn(in: hub)
    XCTAssertEqual(stream.displayedEffort, .value("low"))
    runTurn(in: hub)
    XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, "low", "low"])
    XCTAssertEqual(
      requests.sent.suffix(4), ["session/prompt", "effort=low", "session/prompt", "session/prompt"])

    try whileRunningTurn(in: hub) {
      try select("medium", in: hub)
      try select("low", in: hub)
      XCTAssertEqual(stream.displayedEffort, .value("low"), "使用中の値を選び直すと保留を取り消す")
    }
    runTurn(in: hub)
    XCTAssertEqual(sentEfforts(), ["low"])
  }

  func testIdleChangeIsSentAtOnceAndARefusedValueLeavesTheConversationEffort() throws {
    let hub = try openConversation(launcher: launcher(["--reject-effort", "xhigh"]))
    runTurn(in: hub)
    try select("low", in: hub)
    XCTAssertEqual(sentEfforts(), ["low"])

    for refused in ["xhigh", "unknown"] {
      guard case .rejected = try Support.awaitMain({ await hub.setEffort(refused) }) else {
        return XCTFail("\(refused) は理由を返して拒否する")
      }
    }
    XCTAssertEqual(sentEfforts(), ["low", "xhigh"], "選択肢に無い値は送らない")
    XCTAssertEqual(try savedEffort(of: hub), "low")
    runTurn(in: hub)
    XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, "low"])
  }

  func testEffortChangedInsideTheCLIStaysUntilTheUserSelectsAgain() throws {
    let hub = try openConversation()
    try select("low", in: hub)
    runTurn(in: hub, "!effort-update medium")
    runTurn(in: hub)
    XCTAssertEqual(sentEfforts(), ["low"])
    XCTAssertEqual(usedEfforts(in: hub), ["medium", "medium"])

    try whileRunningTurn(in: hub) { try select("low", in: hub) }
    runTurn(in: hub)
    XCTAssertEqual(usedEfforts(in: hub).last, "low", "保存済みの値と同じでも、使用中の値と違えば送る")
  }

  func testEffortTheCLIRejectsNeverFailsTheConversationAndIsSentAgainOnReconnect() throws {
    try setDefault("xhigh")
    let hub = try openConversation(launcher: launcher(["--reject-effort", "xhigh"]))
    try whileRunningTurn(in: hub) { try select("xhigh", in: hub) }
    runTurn(in: hub)
    runTurn(in: hub)
    XCTAssertEqual(sentEfforts(), ["xhigh", "xhigh"], "開始時と選び直した後に 1 回ずつだけ送る")
    XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, Self.cliSetting, Self.cliSetting])

    restartApp()
    _ = try reopen(hub.conversationId)
    XCTAssertEqual(sentEfforts(), ["xhigh"])
  }

  func testInterruptingWhileSendingEffortSkipsThePrompt() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("effort.gate")
    let hub = try openConversation(launcher: launcher(["--effort-gate", gate.path]))
    try whileRunningTurn(in: hub) { try select("low", in: hub) }
    hub.submitHuman("!say x")
    pumpMain(until: { self.sentEfforts() == ["low"] }, timeout: Support.timeout)

    _ = hub.interrupt()
    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, 1)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .cancelled)
  }

  func testSelectionMadeWhileSendingIsUsedFromTheFollowingTurn() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("effort.gate")
    let hub = try openConversation(launcher: launcher(["--effort-gate", gate.path]))
    try whileRunningTurn(in: hub) { try select("low", in: hub) }
    hub.submitHuman("!say x")
    pumpMain(until: { self.sentEfforts() == ["low"] }, timeout: Support.timeout)

    try select("medium", in: hub)
    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    runTurn(in: hub)

    XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, "low", "medium"])
  }

  private func showStream(of hub: HarnessHub) throws -> HarnessStreamModel {
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)), cwd: hub.cwd,
      hostView: HarnessTabHostView(), binding: .fresh())
    let stream = HarnessStreamModel(body: body)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    addTeardownBlock { @MainActor in body.detachForClose() }
    return stream
  }
}
