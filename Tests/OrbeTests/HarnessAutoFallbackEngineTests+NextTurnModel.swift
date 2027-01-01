import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testNextTurnModelIsAppliedBeforeTheQuotaOfTheOldModelIsJudged() throws {
    let (hub, world) = try startHub(chain: [Support.fake(.claude), Support.fake(.agy)])
    defer { Support.shutdown(hub) }
    let gate = TestScratch.caseDir.appendingPathComponent("finish-turn")
    hub.submitHuman("!await-file \(gate.path)")
    try selectNextTurnCodex(in: hub)
    world.exhaust(.claude)
    hub.submitHuman("!say 次のターン")
    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertEqual(Probe.handoffs(hub).map(\.trigger), [.manual], "利用枠による自動切替ではない")
  }

  func testAutomaticSwitchDuringATurnKeepsADifferentSelectionAndReleasesTheSameOne() throws {
    for (fallback, switches) in [
      (HarnessAgentKind.agy, [HarnessAgentKind.agy, .codex]), (.codex, [.codex]),
    ] {
      let (hub, _) = try startHub(chain: [Support.fake(.claude), Support.fake(fallback)])
      defer { Support.shutdown(hub) }
      let gate = TestScratch.caseDir.appendingPathComponent("finish-\(fallback.rawValue)")
      hub.submitHuman(
        "!await-file \(gate.path)\n!prompt-error-on claude/fake-small -32003 {}\n!say 続き")
      try selectNextTurnCodex(in: hub)
      try Data().write(to: gate)
      Support.waitForOutcomes(in: hub, atLeast: 1)

      XCTAssertEqual(hub.rootSession.kind, fallback, "ターンの続きは優先順の候補が引き受ける")
      XCTAssertEqual(hub.nextTurnModel == nil, fallback == .codex)
      hub.submitHuman("!say 次のターン")
      Support.waitForOutcomes(in: hub, atLeast: 2)
      XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), switches)
      XCTAssertNil(hub.nextTurnModel)
    }
  }

  func testReservedInputStartsOnTheSelectedModelInsteadOfWaitingForRecovery() throws {
    let log = HarnessPromptLog()
    let (hub, world) = try startHub(
      chain: [Support.fake(.claude)],
      launcher: Support.fakeLauncher(defaultArgs: ["--steering"] + log.launchArguments))
    defer { Support.shutdown(hub) }
    let gate = TestScratch.caseDir.appendingPathComponent("finish-turn")
    Support.startSteerableTurn(
      "!await-steer\n!await-file \(gate.path)\n!prompt-error -32003 {}", in: hub)
    try Support.queueAndSendNow("割り込んだ文", in: hub)
    pumpMain(until: { Probe.deliveredCount(hub) == 2 }, timeout: Support.timeout, "割り込みの受理")
    try selectNextTurnCodex(in: hub)
    hub.submitHuman("!say 次のターン")
    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertTrue(Probe.exhaustedLogs(hub).isEmpty, "回復待ちに入らない")
    XCTAssertTrue(world.timers.isEmpty)
    let outcomes = Probe.outcomes(hub)
    guard outcomes.count == 2, case .failed(_, _, .some) = outcomes[0],
      case .completed(_, _, _, let meta) = outcomes[1]
    else { return XCTFail("枯渇したターンを閉じてから、予約した発言のターンを始める: \(outcomes)") }
    XCTAssertEqual(meta?.kind, .codex)
    XCTAssertEqual(Probe.handoffs(hub).map(\.trigger), [.manual])
    XCTAssertNil(hub.nextTurnModel)
    XCTAssertNil(hub.rootExhaustedStopBanner)
    let prompt = try XCTUnwrap(log.texts.last)
    XCTAssertTrue(prompt.contains("割り込んだ文"), "途切れたターンに届いていた発言を添える")
    XCTAssertTrue(prompt.contains("!say 次のターン"))
  }

  func testExhaustedTurnWaitsForRecoveryUnlessBothInputAndSelectionAreReserved() throws {
    enum Reserved: CaseIterable { case selection, selectionAndChildReport, input }
    for reserved in Reserved.allCases {
      let (hub, _) = try startHub(chain: [Support.fake(.claude)])
      defer { Support.shutdown(hub) }
      let gate = TestScratch.caseDir.appendingPathComponent("finish-\(reserved)")
      let child = try Support.toolLine("Agent", ["prompt": "!say 子の結果"])
      hub.submitHuman(
        (reserved == .selectionAndChildReport ? child + "\n" : "")
          + "!await-file \(gate.path)\n!prompt-error -32003 {}")
      switch reserved {
      case .selection: try selectNextTurnCodex(in: hub)
      case .selectionAndChildReport:
        try selectNextTurnCodex(in: hub)
        pumpMain(
          until: { hub.rootSession.inbox.map(\.delivery.kind) == [.childDone] },
          timeout: Support.timeout, "子の報告の到着")
      case .input: hub.submitHuman("!say 次のターン")
      }
      try Data().write(to: gate)
      pumpMain(
        until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "\(reserved): 回復待ち")

      guard reserved != .input else { continue }
      XCTAssertEqual(hub.nextTurnModel?.selection.kind, .codex, "\(reserved)")
      hub.submitHuman("!say 新しい発言")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertEqual(hub.rootSession.kind, .codex, "\(reserved): 新しい発言は選んだモデルで始まる")
      XCTAssertNil(hub.nextTurnModel)
    }
  }

  func testAutomaticHandoffTellsTheNewCLIWhichQuestionTheResentAnswerBelongsTo() throws {
    let dump = TestScratch.caseDir.appendingPathComponent("codex-session.json").path
    let (hub, _) = try startHub(
      chain: [Support.fake(.claude), Support.fake(.codex)],
      launcher: Support.fakeLauncher(argsByKind: [.codex: ["--dump-session", dump]]))
    defer { Support.shutdown(hub) }
    let question: [String: Any] = [
      "question": "どちらで進めますか", "header": "方式", "multiSelect": false,
      "options": [["label": "案 A", "description": "既存を拡張する"]],
    ]
    hub.submitHuman(try Support.toolLine("AskUserQuestion", ["questions": [question]]))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let pending = try XCTUnwrap(hub.inquiries.first)
    try hub.answer(
      inquiryId: pending.id,
      with: .question(answers: ["案 A\n!prompt-error-on claude/fake-small -32003 {}"]))
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(Probe.handoffs(hub).map(\.trigger), [.quotaExhausted])
    let context = try XCTUnwrap(
      HarnessParentHandoffTestSupport.systemPromptText(HarnessTestSupport.readJSON(atPath: dump)))
    XCTAssertTrue(
      context.contains("（回答済み）\n  方式: どちらで進めますか\n  - 案 A: 既存を拡張する"), context)
  }

  func selectNextTurnCodex(in hub: HarnessHub) throws {
    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-small"), origin: .manual)
    }
    XCTAssertEqual(result, .appliesNextTurn)
  }
}
