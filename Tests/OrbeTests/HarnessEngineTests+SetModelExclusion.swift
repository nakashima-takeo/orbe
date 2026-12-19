import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親の `setModel` の排他（ターン進行中・開始待ち中・他切替実行中の拒否）と、切替待機中の入力の保留を守る。
///
/// 壊れると何が起きるか: ターンの途中でモデルが入れ替わる、切替中に届いた入力が旧モデルで実行される。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// 親の `setModel` はターン進行中・開始待ち中・他切替実行中に拒否され、
  /// 切替待機中に届いた入力は切替完了後に新モデルで開始される。
  func testSetModelExcludesConcurrentAndActiveTurnAndHoldsInboxUntilDone() throws {
    // (1) ターン進行中・開始待ち中の拒否。
    let fakeHub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude))
    }
    defer { Support.shutdown(fakeHub) }
    // 同一 MainActor ターン内で直後に呼び、ターン未開始（hasStartingInbox == true, turn == nil）での拒否を検証する。
    let (queuedReject, deliveredBeforeTurn) = try Support.awaitMain {
      fakeHub.submitHuman("!permission gate-model")
      let result = await fakeHub.setModel("fake-large", origin: .manual)
      return (result, Support.deliveredItems(in: fakeHub, sessionId: "s1"))
    }
    XCTAssertTrue(deliveredBeforeTurn.isEmpty, "ターン開始前の開始待ち受信箱あり状態で拒否される")
    guard case .rejected = queuedReject else { return XCTFail("開始待ち中は拒否: \(queuedReject)") }
    let gate = try Support.waitForPermission(in: fakeHub, title: "gate-model", sessionId: "s1")
    let activeReject = try Support.awaitMain {
      await fakeHub.setModel("fake-large", origin: .manual)
    }
    guard case .rejected = activeReject else { return XCTFail("ターン進行中は拒否: \(activeReject)") }
    try fakeHub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: fakeHub, atLeast: 1)

    // (2) 並行 setModel 拒否と切替待機中の受信箱保留 → 完了後に新モデルで実行。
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
