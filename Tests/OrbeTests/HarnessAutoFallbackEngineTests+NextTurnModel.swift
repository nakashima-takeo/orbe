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
    for isFromDevice in [false, true] {
      let (hub, world) = try startHub(chain: [Support.fake(.claude)])
      defer { Support.shutdown(hub) }
      let gate = TestScratch.caseDir.appendingPathComponent("finish-\(isFromDevice)")
      hub.submitHuman("!await-file \(gate.path)\n!prompt-error -32003 {}")
      try selectNextTurnCodex(in: hub)
      let next = "!say 次のターン"
      XCTAssertTrue(isFromDevice ? hub.queueHuman(next, id: UUID()) : hub.submitHuman(next))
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
    }
  }

  func testExhaustedTurnWaitsForRecoveryUnlessBothInputAndSelectionAreReserved() throws {
    let child = try Support.toolLine("Agent", ["prompt": "!say 子の結果"])
    for (selectsModel, work, queued) in [
      (false, "", HarnessDeliveryKind.human), (true, child + "\n", .childDone),
    ] {
      let (hub, _) = try startHub(chain: [Support.fake(.claude)])
      defer { Support.shutdown(hub) }
      let gate = TestScratch.caseDir.appendingPathComponent("finish-\(selectsModel)")
      hub.submitHuman(work + "!await-file \(gate.path)\n!prompt-error -32003 {}")
      if selectsModel {
        try selectNextTurnCodex(in: hub)
      } else {
        pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout, "ターンの開始")
        hub.submitHuman("!say 次のターン")
      }
      pumpMain(
        until: { hub.rootSession.inbox.map(\.delivery.kind) == [queued] },
        timeout: Support.timeout, "\(queued): 次のターンへの予約")
      try Data().write(to: gate)
      pumpMain(
        until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "\(queued): 回復待ち")

      XCTAssertEqual(Support.outcomeCount(in: hub), 0, "\(queued): 途切れたターンを閉じない")
      guard selectsModel else { continue }
      hub.submitHuman("!say 新しい発言")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertEqual(hub.rootSession.kind, .codex, "新しい発言は選んだモデルで始まる")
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
    pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout, "ターンの開始")
    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-small"), origin: .manual)
    }
    XCTAssertEqual(result, .appliesNextTurn)
  }
}
