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

  func testModelChangedInsideTheCLIIsSavedWithTheEffortItReports() throws {
    for (selected, reported) in [(nil, Self.cliSetting), ("xhigh", "medium")] {
      let saved = [Self.large, selected == nil ? nil : reported]
      let hub = try openConversation(.codex)
      if let selected { try select(selected, in: hub) }

      runTurn(in: hub, "!config-update \(Self.large)")
      let session = hub.sessionSnapshot(id: "s1")
      XCTAssertEqual([session?.model, session?.effort], [Self.large, reported])
      XCTAssertEqual(try savedModelAndEffort(of: hub), saved)

      runTurn(in: hub, "!effort-update low")
      XCTAssertEqual(try savedModelAndEffort(of: hub), saved, "effort だけの変更では保存値を変えない")
    }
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

  func testInputWaitsAndOtherSwitchesAreRefusedUntilTheCLIAcceptsTheEffort() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("effort.gate")
    let hub = try openConversation(launcher: launcher(["--effort-gate", gate.path]))
    runTurn(in: hub)
    var result: HarnessSetEffortResult?
    Task { @MainActor in result = await hub.setEffort("low") }
    pumpMain(until: { self.sentEfforts() == ["low"] }, timeout: Support.timeout)

    let model = try Support.awaitMain { await hub.setModel(Self.large, origin: .manual) }
    guard case .rejected = model else { return XCTFail("モデルの切替を拒否する: \(model)") }
    let policy = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = policy else { return XCTFail("承認ポリシーの切替を拒否する: \(policy)") }
    hub.submitHuman("!say x")
    XCTAssertEqual(hub.queuedHumanInputs, ["!say x"])
    pumpMain(until: { hub.rootSession.pumpTask == nil }, timeout: Support.timeout)

    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(result, .changed)
    XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, "low"])
  }

  func testInvalidModelReportKeepsTheModelAndTheEffortInUse() throws {
    let efforts = #"{"fake-small":{"values":["low","high"]}," ":{"values":["low","high"]}}"#
    let hub = try openConversation(launcher: launcher(efforts: efforts))

    runTurn(in: hub, "!config-update  \n!say x")

    guard case .outcome(.completed(_, _, _, let meta)) = hub.entries(forSession: "s1").last else {
      return XCTFail("ターンは完了する")
    }
    XCTAssertEqual([meta?.model, meta?.effort], [Self.small, Self.cliSetting])
    let session = hub.sessionSnapshot(id: "s1")
    XCTAssertEqual([session?.model, session?.effort], [Self.small, Self.cliSetting])
  }

  func testInterruptingWhileSendingEffortReturnsTheInputWithoutDeliveringIt() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("effort.gate")
    let hub = try openConversation(launcher: launcher(["--effort-gate", gate.path]))
    try whileRunningTurn(in: hub) { try select("low", in: hub) }
    hub.submitHuman("!say x")
    pumpMain(until: { self.sentEfforts() == ["low"] }, timeout: Support.timeout)

    XCTAssertEqual(hub.queuedHumanInputs, ["!say x"])
    XCTAssertEqual(hub.interrupt().map(\.shown), ["!say x"])
    try Data().write(to: gate)
    pumpMain(until: { hub.rootSession.pumpTask == nil }, timeout: Support.timeout)

    XCTAssertEqual(HarnessAutoFallbackProbe.deliveredCount(hub), 1)
    XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, 1)
    runTurn(in: hub)
    XCTAssertEqual(sentEfforts(), ["low"])
    XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, "low"])
  }

  func testChildReportArrivingWhileSendingEffortSurvivesAnInterruptAndAnExit() throws {
    for exits in [false, true] {
      requests.clear()
      let gate = TestScratch.caseDir.appendingPathComponent("effort-\(exits).gate")
      let gated = launcher(["--effort-gate", gate.path])
      var hub = try openConversation(launcher: gated)
      Support.prioritize(hub, Support.fake(.claude))
      let agent = try Support.toolLine(
        "Agent", ["prompt": "!permission child\n!say 子の報告"])
      hub.submitHuman("\(agent)\n!permission parent")
      let child = try Support.waitForPermission(in: hub, title: "child")
      let parent = try Support.waitForPermission(in: hub, title: "parent")
      try select("low", in: hub)
      try hub.answer(inquiryId: parent.id, with: .permission(optionId: "allow"))
      Support.waitForOutcomes(in: hub, atLeast: 1)
      try hub.answer(inquiryId: child.id, with: .permission(optionId: "allow"))
      pumpMain(until: { self.sentEfforts() == ["low"] }, timeout: Support.timeout)

      if exits { restartApp() } else { _ = hub.interrupt() }
      try Data().write(to: gate)
      if exits { hub = try reopen(hub.conversationId, launcher: gated) }
      runTurn(in: hub)

      let prompt = requests.all.last { $0["method"]?.stringValue == "session/prompt" }
      let text = prompt?["params"]?["prompt"]?.arrayValue?.first?["text"]?.stringValue
      XCTAssertEqual(text?.contains("子の報告"), true, exits ? "終了" : "中断")
    }
  }

  func testEffortSelectedDuringARecoveryWaitIsSentBeforeTheTurnContinues() throws {
    for interrupts in [false, true] {
      requests.clear()
      let gate = TestScratch.caseDir.appendingPathComponent("effort-\(interrupts).gate")
      let hub = try openConversation(launcher: launcher(["--effort-gate", gate.path]))
      let world = HarnessFallbackWorld(chain: [Support.fake(.claude)])
      world.install(on: hub)
      hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
      pumpMain(
        until: { HarnessAutoFallbackProbe.isWaitingRecovery(hub) }, timeout: Support.timeout)
      try select("low", in: hub)
      world.recover(.claude)
      world.fireLatestTimer()
      pumpMain(until: { self.sentEfforts() == ["low"] }, timeout: Support.timeout)

      if interrupts { _ = hub.interrupt() }
      try Data().write(to: gate)
      pumpMain(until: { hub.rootSession.pumpTask == nil }, timeout: Support.timeout)

      XCTAssertEqual(HarnessAutoFallbackProbe.deliveredCount(hub), 1)
      let session = hub.sessionSnapshot(id: "s1")
      if interrupts {
        XCTAssertEqual(requests.sent.last, "effort=low")
        XCTAssertEqual(session?.state, .cancelled)
      } else {
        XCTAssertEqual(
          requests.sent.suffix(3), ["session/prompt", "effort=low", "session/prompt"])
        XCTAssertEqual(usedEfforts(in: hub), ["low"])
      }
    }
  }

  func testSelectionWhileSendingEffortIsRefused() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("effort.gate")
    let hub = try openConversation(launcher: launcher(["--effort-gate", gate.path]))
    try whileRunningTurn(in: hub) { try select("low", in: hub) }
    hub.submitHuman("!say x")
    pumpMain(until: { self.sentEfforts() == ["low"] }, timeout: Support.timeout)

    XCTAssertEqual(
      try Support.awaitMain { await hub.setEffort("medium") },
      .rejected(HarnessEffortChangeBlocker.effortChanging.message))
    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(usedEfforts(in: hub), [Self.cliSetting, "low"])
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
