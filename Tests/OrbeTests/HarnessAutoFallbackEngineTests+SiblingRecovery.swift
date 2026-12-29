import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testSiblingDefaultChangesDoNotRestartSuppressedExplicitModels() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let gate = TestScratch.caseDir.appendingPathComponent("verify-")
    let opusGate = gate.appendingPathExtension("opus")
    let sonnetGate = gate.appendingPathExtension("sonnet")
    defer {
      try? FileManager.default.removeItem(at: opusGate)
      try? FileManager.default.removeItem(at: sonnetGate)
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    let script = try makeFixedModelAdapter()
    var launches = 0
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            launches += 1
            guard launches <= 7 else { throw HarnessAdapterError.adapterNotInstalled(kind) }
            let model = launches == 1 ? "opus" : "sonnet"
            return HarnessAdapterCommand(executable: script, arguments: [model, gate.path])
          }))
    }
    let world = installSharedQuota(on: hub, in: runtime)
    world.chain = [Support.fake(.claude, "opus"), Support.fake(.claude, "sonnet")]
    let opus = try startFixedChild("opus", id: "s2", in: hub)
    let sonnet = try startFixedChild("sonnet", id: "s3", in: hub)
    publishExhaustion("plan", in: runtime)
    hub.submitHuman(
      try [opus, sonnet].map {
        try Support.toolLine("Agent", ["resume": $0.id, "prompt": "再開"])
      }.joined(separator: "\n"))
    pumpMain(
      until: { opus.recoveryWait != nil && sonnet.recoveryWait != nil }, "子 2 件の回復待ち")
    publishExhaustion("seven_day_sonnet", in: runtime)
    try releaseQuotaResponse(at: opusGate, waitingFor: sonnet, launches: { launches }, count: 4)
    XCTAssertEqual(sonnet.recoveryWait?.detail.candidates.last?.model, "sonnet")
    try releaseQuotaResponse(at: sonnetGate, waitingFor: opus, launches: { launches }, count: 6)
    XCTAssertEqual(opus.recoveryWait?.excludedFromUsageProbeUntilTimer, [world.chain[0].key])
    pumpMain(
      until: { opus.pumpTask == nil && sonnet.pumpTask == nil }, "両方の回復確認の終了")
    XCTAssertEqual(launches, 7)
    XCTAssertEqual(hub.verifiedModelChoice(for: .claude)?.currentValue, "sonnet")
    XCTAssertEqual(sonnet.recoveryWait?.excludedFromUsageProbeUntilTimer, [world.chain[1].key])
    XCTAssertEqual(world.pendingTimers.count, 2)
    XCTAssertEqual(Probe.deliveredCount(hub, opus.id), 1)
    XCTAssertEqual(Probe.deliveredCount(hub, sonnet.id), 1)
  }

  private func startFixedChild(_ model: String, id: String, in hub: HarnessHub) throws
    -> HarnessSession
  {
    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "claude", "model": model, "prompt": "初回"]))
    pumpMain(
      until: {
        hub.sessionById[id]?.process == HarnessProcessState.none
          && Probe.outcomes(hub, id).count == 1 && hub.rootSession.pumpTask == nil
      }, "子の初回実行と休止")
    let child = try XCTUnwrap(hub.sessionById[id])
    XCTAssertEqual(child.currentModel, model)
    return child
  }

  private func releaseQuotaResponse(
    at gate: URL, waitingFor sibling: HarnessSession, launches: () -> Int, count: Int
  ) throws {
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: gate.path) && launches() >= count
          && sibling.pumpTask == nil
      }, "他方の切替失敗と再予約")
    XCTAssertEqual(launches(), count)
    XCTAssertNotNil(sibling.recoveryWait?.cancelTimer)
    try FileManager.default.removeItem(at: gate)
  }

  private func makeFixedModelAdapter() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "fixed_model.py",
      body: """
        import json, sys, time
        from pathlib import Path
        model, gate = sys.argv[1:]
        for line in sys.stdin:
          msg = json.loads(line)
          method = msg.get("method")
          response = {"jsonrpc": "2.0", "id": msg.get("id")}
          if method == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}, "quota": {}}
            result = {"protocolVersion": 1, "agentCapabilities": caps}
          elif method in ("session/new", "session/resume"):
            resumed = method == "session/resume"
            if resumed: model = msg["params"]["sessionId"]
            result = {"sessionId": model, "configOptions": [
              {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
               "currentValue": "auto", "options": [{"value": "auto", "name": "Auto"}]},
              {"id": "model", "name": "Model", "category": "model", "type": "select",
               "currentValue": model, "options": [
                 {"value": "default", "name": "Default", "description": model},
                 {"value": model, "name": model}]}]}
          elif method == "quota/status":
            if resumed:
              pending = Path(gate + "." + model)
              pending.touch()
              while pending.exists(): time.sleep(0.005)
            weekly = "seven_day_" + model
            result = {"pools": [
              {"poolId": "plan", "state": "available", "meters": [
                {"meterId": "five_hour", "usedPercent": 10, "window": "PT5H"}]},
              {"poolId": weekly, "state": "exhausted", "meters": [
                {"meterId": weekly, "usedPercent": 100, "window": "P7D"}]}] if resumed else []}
          elif method == "session/set_config_option":
            response["error"] = {"code": -32602, "message": "model"}
          elif method == "session/prompt":
            result = {"stopReason": "end_turn"}
          else:
            continue
          if "error" not in response: response["result"] = result
          print(json.dumps(response), flush=True)
        """)
  }
}
