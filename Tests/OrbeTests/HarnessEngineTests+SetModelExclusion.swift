import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testModelSelectedBeforeOrDuringATurnAppliesFromTheNextTurn() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude))
    }
    defer { Support.shutdown(hub) }
    let (queued, deliveredBeforeTurn) = try Support.awaitMain {
      hub.submitHuman("!permission gate-model")
      let result = await hub.setModel("fake-large", origin: .manual)
      return (result, Support.deliveredItems(in: hub, sessionId: "s1"))
    }
    XCTAssertEqual(queued, .appliesNextTurn)
    XCTAssertTrue(deliveredBeforeTurn.isEmpty, "前提: 発言はまだ開始待ち")

    let gate = try Support.waitForPermission(in: hub, title: "gate-model", sessionId: "s1")
    XCTAssertEqual(hub.rootSession.currentModel, "fake-large", "開始待ちの発言は、選んだモデルで始まる")
    XCTAssertNil(hub.nextTurnModel)

    let active = try Support.awaitMain { await hub.setModel("fake-small", origin: .manual) }
    XCTAssertEqual(active, .appliesNextTurn)
    XCTAssertEqual(hub.rootSession.currentModel, "fake-large", "進行中のターンのモデルは変わらない")
    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(
      until: { hub.rootSession.pumpTask == nil }, timeout: Support.timeout, "ターン終了後の処理の完了")
    XCTAssertEqual(hub.rootSession.currentModel, "fake-large", "次の発言が来るまで切り替えない")

    hub.submitHuman("!say 次のターン")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(hub.rootSession.currentModel, "fake-small")
    XCTAssertNil(hub.nextTurnModel)
  }

  func testSetModelRejectsConcurrentSwitchAndHoldsInboxUntilDone() throws {
    let reqFlag = TestScratch.caseDir.appendingPathComponent("sm-req.flag").path
    let replyFlag = TestScratch.caseDir.appendingPathComponent("sm-reply.flag").path
    let promptLog = TestScratch.caseDir.appendingPathComponent("sm-prompts.log").path
    defer { _ = try? Data("1".utf8).write(to: URL(fileURLWithPath: replyFlag)) }
    let script = try HarnessTestSupport.makePythonScript(
      named: "gated_set_model_hold.py",
      body: Self.gatedSetModelPython(
        reqFlag: reqFlag, replyFlag: replyFlag, promptLogPath: promptLog))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    defer { Support.shutdown(hub) }

    var firstResult: HarnessSetModelResult?
    let switchTask = Task { @MainActor in
      firstResult = await hub.setModel("fake-large", origin: .manual)
    }
    defer { switchTask.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: reqFlag) }, timeout: Support.timeout)

    let concurrentReject = try Support.awaitMain {
      await hub.setModel("fake-small", origin: .manual)
    }
    guard case .rejected = concurrentReject else {
      return XCTFail("並行 setModel は拒否: \(concurrentReject)")
    }
    hub.submitHuman("after-switch")
    XCTAssertTrue(
      holds(for: 0.15) {
        Support.deliveredItems(in: hub, sessionId: "s1").isEmpty
          && !FileManager.default.fileExists(atPath: promptLog)
      },
      "モデル切替応答待ち中は親ターン開始を保留する")
    try Data("1".utf8).write(to: URL(fileURLWithPath: replyFlag))
    pumpMain(until: { firstResult == .switched("fake-large") }, timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let logged = try String(contentsOfFile: promptLog, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertEqual(logged, "fake-large", "保留入力は切替完了後に新モデルで実行される")
  }
}
