import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

private typealias Support = HarnessEngineTestSupport

extension HarnessUsageEngineTests {
  private func lastOutcome(_ hub: HarnessHub) -> HarnessTurnOutcome? {
    hub.entries(forSession: "s1").compactMap { entry -> HarnessTurnOutcome? in
      if case .outcome(let outcome) = entry { return outcome }
      return nil
    }.last
  }

  private func startAgyHub(
    verifier: @escaping @MainActor (String?) async -> HarnessAgyExhaustionVerification
  ) throws -> HarnessHub {
    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions(kind: .agy)) }
    hub.agyQuotaVerifier = { model, _ in await verifier(model) }
    return hub
  }

  func testQuotaExceededPromptErrorFailsTurnAndNotifiesUsageStore() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude))
    }
    defer { Support.shutdown(hub) }
    var signals: [HarnessUsageSignal] = []
    hub.onUsageSignal = { signals.append($0) }

    hub.submitHuman("!prompt-error -32000 {}")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    hub.submitHuman(
      #"!prompt-error -32003 {"poolId":"seven_day_opus","resetsAt":"2026-12-20T21:00:00Z"}"#)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    guard case .failed = lastOutcome(hub) else {
      return XCTFail("上限到達のターンは失敗で終わる: \(String(describing: lastOutcome(hub)))")
    }
    guard signals.count == 1, case .quotaExceeded(.claude, _, _, let detail, _) = signals[0] else {
      return XCTFail("上限到達のターンだけが 1 回通知する: \(signals)")
    }
    XCTAssertEqual(detail.poolId, "seven_day_opus")
    XCTAssertEqual(detail.resetsAt, HarnessACPDecode.rfc3339Date("2026-12-20T21:00:00Z"))
    XCTAssertEqual(detail.source, .acpError)
  }

  private func makeQuotaExceededHintsScript() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "quota_exceeded_hints_acp.py",
      body: """
        import json, sys
        desc = sys.argv[1]
        default_opt = {"value": "default", "name": "Default"}
        if desc != "none":
          default_opt["description"] = desc
        opts = [
          {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
           "currentValue": "auto", "options": [
             {"value": "default", "name": "Ask"}, {"value": "auto", "name": "Auto"},
             {"value": "agent", "name": "Agent"}, {"value": "bypassPermissions", "name": "Never"}]},
          {"id": "model", "name": "Model", "category": "model", "type": "select",
           "currentValue": "default", "options": [default_opt]}
        ]
        def send(obj): print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"protocolVersion": 1, "agentCapabilities": caps}})
          elif m == "session/new":
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"sessionId": "s-q", "configOptions": opts}})
          elif m == "session/set_config_option":
            cid, val = msg["params"]["configId"], msg["params"]["value"]
            for o in opts:
              if o["id"] == cid:
                o["currentValue"] = val
            send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
          elif m == "session/prompt":
            send({"jsonrpc": "2.0", "id": mid,
                  "error": {"code": -32003, "message": "quota",
                            "data": {"rateLimit": {"rateLimitType": "overage", "status": "exceeded"}}}})
        """)
  }

  func testQuotaExceededAttachesClaudeSessionHintsAndExcludesOtherCLIs() throws {
    let script = try makeQuotaExceededHintsScript()

    func captureHints(kind: HarnessAgentKind, desc: String) throws -> HarnessQuotaModelHints? {
      let hub = try Support.awaitMain {
        try await HarnessHub.start(
          Support.makeOptions(
            kind: kind,
            launcher: { _ in HarnessAdapterCommand(executable: script, arguments: [desc]) }))
      }
      defer { Support.shutdown(hub) }
      var signals: [HarnessUsageSignal] = []
      hub.onUsageSignal = { signals.append($0) }
      hub.submitHuman("trigger")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      guard signals.count == 1, case .quotaExceeded(_, let model, let hints, _, _) = signals[0]
      else {
        XCTFail("quotaExceeded が 1 回送出されない: \(signals)")
        return nil
      }
      XCTAssertEqual(model, "default")
      return hints
    }

    XCTAssertEqual(
      try captureHints(kind: .claude, desc: "Opus 4.6"),
      HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6"),
      "claude セッションの default 選択肢ヒントが添付される")
    XCTAssertEqual(
      try captureHints(kind: .claude, desc: "none"),
      .empty,
      "description の無い claude 非空選択肢は nil でなく .empty を添付し共有キャッシュ混入を防ぐ")
    XCTAssertNil(
      try captureHints(kind: .codex, desc: "Opus 4.6"),
      "非 claude CLI の選択肢は sessionModelHints へ混入させない")
  }

  func testAgyWarningVerifiedAsExhaustedFailsTurn() throws {
    var verifiedModels: [String?] = []
    let hub = try startAgyHub { model in
      verifiedModels.append(model)
      return HarnessFallbackFixtures.verifiedAgyExhaustion(
        HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil))
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      """
      !say-json "回答の途中です。\\n"
      !say ⚠
      !say  Quota exceeded.
      """)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(
      lastOutcome(hub), .failed(reason: HarnessMessages.agyQuotaExceededError, waits: []))
    XCTAssertEqual(verifiedModels.count, 1)
  }

  func testAgyTurnCompletesUnlessWarningIsVerified() throws {
    var verifyCount = 0
    let hub = try startAgyHub { _ in
      verifyCount += 1
      return .notExhausted
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say ⚠ Quota exceeded.")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .completed = lastOutcome(hub) else {
      return XCTFail("未超過なら完了する: \(String(describing: lastOutcome(hub)))")
    }
    hub.submitHuman("!say done")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    guard case .completed = lastOutcome(hub) else {
      return XCTFail("警告の無いターンは完了する: \(String(describing: lastOutcome(hub)))")
    }
    XCTAssertEqual(verifyCount, 1, "警告の無いターンでは裏取りしない")
  }

  func testInterruptDuringAgyVerificationCancelsTurnAndVerification() throws {
    let gate = AsyncGate()
    let hub = try startAgyHub { _ in
      guard await gate.wait() else { return .inconclusive }
      return HarnessFallbackFixtures.verifiedAgyExhaustion(
        HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil))
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say ⚠ Quota exceeded.")
    pumpMain(until: { gate.hasEntered })
    _ = hub.interrupt()
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(lastOutcome(hub), .cancelled(cause: .interrupt))
    XCTAssertTrue(gate.wasCancelled, "裏取りの待機を取り消す")
  }
}
