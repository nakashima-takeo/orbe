import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func makeClaudeDefaultQuotaScript() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "claude_default_verify_acp.py",
      body: """
        import json, signal, sys, time
        from pathlib import Path
        desc, opus_reset = sys.argv[1], sys.argv[2]
        gate = sys.argv[4] if len(sys.argv) > 4 else ""
        behavior = sys.argv[5] if len(sys.argv) > 5 else ""
        def pause():
          if not gate: return
          pending = Path(gate)
          pending.touch()
          while pending.exists(): time.sleep(0.005)
        if behavior == "hold-close":
          def close(*args):
            pause()
            sys.exit(0)
          signal.signal(signal.SIGTERM, close)
        opus_used = int(sys.argv[3]) if len(sys.argv) > 3 else 100
        opus_state = "exhausted" if opus_used >= 100 else "available"
        opus_meter = {"meterId": "seven_day_opus", "usedPercent": opus_used, "window": "P7D",
                      "resetsAt": opus_reset}
        if opus_used >= 100:
          opus_meter["status"] = "exceeded"
        opts = [
          {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
           "currentValue": "auto", "options": [{"value": "auto", "name": "Auto"}]},
          {"id": "model", "name": "Model", "category": "model", "type": "select",
           "currentValue": "default",
           "options": [
             {"value": "default", "name": "Default", "description": desc},
             {"value": "claude-sonnet-4-6", "name": "Sonnet 4.6"}
           ]}
        ]
        quota = {
          "pools": [
            {"poolId": "plan", "state": "available", "meters": [
              {"meterId": "five_hour", "usedPercent": 10, "window": "PT5H"}
            ]},
            {"poolId": "seven_day_opus", "label": "Opus", "state": opus_state,
             "meters": [opus_meter]}
          ]
        }
        if behavior in ("sonnet", "sonnet-overage"):
          quota["pools"][1]["poolId"] = opus_meter["meterId"] = "seven_day_sonnet"
          quota["pools"][1]["label"] = "Sonnet"
        if behavior in ("overage", "sonnet-overage", "default-only-overage"):
          quota["pools"].append({"poolId": "extra_usage", "state": "available", "meters": []})
        if behavior == "saved-sonnet":
          opts[1]["currentValue"] = "claude-sonnet-4-6"
        if behavior in ("default-only", "default-only-overage"):
          opts[1]["options"] = opts[1]["options"][:1]
        if behavior in ("next-model", "quota-next-model", "return-default", "notify-next-model"):
          opts[1]["options"].append({"value": "claude-haiku-4-5", "name": "Haiku 4.5"})
        \(quotaAdapterRequests)
        """)
  }

  private var quotaAdapterRequests: String {
    """
    def send(obj): print(json.dumps(obj), flush=True)
    for line in sys.stdin:
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}, "quota": {}}
        if behavior == "no-quota":
          del caps["quota"]
          pause()
        send({"jsonrpc": "2.0", "id": mid,
              "result": {"protocolVersion": 1, "agentCapabilities": caps}})
      elif m in ("session/new", "session/resume"):
        send({"jsonrpc": "2.0", "id": mid,
              "result": {"sessionId": "s-cl", "configOptions": opts}})
      elif m == "session/set_config_option":
        if msg["params"]["configId"] == "model":
          value = msg["params"]["value"]
          if len(sys.argv) > 7:
            with open(sys.argv[7], "a") as log: print(value, file=log)
          if behavior in ("reject-model", "notify-next-model") and value == "claude-sonnet-4-6":
            if behavior == "notify-next-model":
              opts[1]["currentValue"] = "claude-haiku-4-5"
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                  "sessionId": "s-cl", "update": {"sessionUpdate": "config_option_update",
                  "configOptions": [opts[0], dict(opts[1], options=[])]}}})
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": "model"}})
            continue
          if behavior in ("overage", "sonnet", "sonnet-overage", "empty-choices"):
            opts[1]["currentValue"] = value
          if behavior in ("unexpected-model", "next-model", "return-default"):
            opts[1]["currentValue"] = "claude-haiku-4-5"
          if behavior == "return-default" and value == "claude-haiku-4-5":
            opts[1]["currentValue"] = "default"
          if behavior == "empty-choices": opts[1]["options"] = []
        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
      elif m == "quota/status":
        if behavior == "early-unsupported":
          send({"jsonrpc": "2.0", "method": "quota/status_update", "params": quota})
        if behavior == "limit-unsupported":
          limit = {"rateLimitType": "seven_day_opus", "status": "rejected", "utilization": 1}
          send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "s-cl", "update": {
                  "sessionUpdate": "usage_update", "_meta": {"_claude/rateLimit": limit}}}})
        if behavior in ("early", "early-stale"):
          opts[1]["currentValue"] = "claude-sonnet-4-6"
          send({"jsonrpc": "2.0", "method": "quota/status_update", "params": quota})
          send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "s-cl", "update": {
                  "sessionUpdate": "config_option_update", "configOptions": opts}}})
        if behavior != "hold-close": pause()
        if behavior.endswith("unsupported") or behavior == "early":
          code = -32603 if behavior == "early" else -32601
          send({"jsonrpc": "2.0", "id": mid, "error": {"code": code, "message": "quota"}})
        else:
          send({"jsonrpc": "2.0", "id": mid, "result": quota})
      elif m == "session/prompt":
        if behavior in ("quota-mismatch", "quota-next-model"):
          behavior = behavior.split("-", 1)[1]
          send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32003, "message": "quota"}})
          continue
        if len(sys.argv) > 6 and sys.argv[6]: Path(sys.argv[6]).touch()
        if behavior == "saved-sonnet":
          send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32003, "message": "quota"}})
          continue
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    """
  }

  func publishExhaustion(_ pool: String, in runtime: HarnessRuntime) {
    let weekly = pool != "plan"
    let meter = HarnessACPQuotaMeter(
      meterId: weekly ? pool : "five_hour", label: nil, usedPercent: 100,
      window: weekly ? "P7D" : "PT5H", resetsAt: nil, status: .exceeded)
    let status = HarnessACPQuotaStatus(pools: [
      HarnessACPQuotaPool(
        poolId: pool, label: nil, description: nil, state: .exhausted, meters: [meter])
    ])
    runtime.usageStore.handleSignal(.quotaStatusUpdated(kind: .claude, status: status))
  }

  func installSharedQuota(
    on hub: HarnessHub, in runtime: HarnessRuntime, useRuntimeServices: Bool = false
  ) -> HarnessFallbackWorld {
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.claude, "default"), Support.fake(.codex)])
    if !useRuntimeServices { world.install(on: hub) }
    hub.fallbackLaunchContextProvider = { [weak hub] in
      world.quotas[.claude] = runtime.usageStore.quota(for: .claude)
      world.modelHints = runtime.hubRegistry.quotaModelHints(preferredHub: hub)
      return world.context
    }
    return world
  }

  func testVerificationPublishesQuotaAndChoiceTogetherToOtherStoppedHub() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    registry.commitModelCache(
      kind: .claude, choice: claudeDefaultChoice("Sonnet 4.6"), origin: .acp)
    publishExhaustion("seven_day_sonnet", in: runtime)
    let other = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .codex, model: "fake-small"))
    }
    let stopped = installSharedQuota(on: other, in: runtime)
    stopped.reserved = [
      HarnessQuotaPoolKey(kind: .codex, poolId: HarnessQuotaPool.codexBasePoolId),
      HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_sonnet"),
    ]
    other.submitHuman("!say 温存")
    pumpMain(until: { other.rootExhaustedStopBanner != nil }, "温存による停止")
    let banner = try XCTUnwrap(other.rootExhaustedStopBanner)

    let hub = try openRegistryCodexHub(
      in: registry, script: makeClaudeDefaultQuotaScript(),
      resetText: iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900)))
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    installRegistryWorld(world, on: hub, registry: registry)
    world.exhaust(.codex)
    world.exhaust(.claude)
    hub.submitHuman("!say 回復待ち")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "回復待ちへの移行")
    var reasons: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { reasons.append($0) }
    let start = runtime.policySignals.revision
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(
      until: { hub.rootSession.pumpTask == nil }, timeout: Support.timeout, "裏取り後の再予約")
    XCTAssertEqual(registry.quotaModelHints().claudeDefaultDescription, "Opus 4.6")
    XCTAssertTrue(
      runtime.usageStore.quota(for: .claude).pools.contains { $0.id == "seven_day_opus" })
    XCTAssertTrue(reasons.contains(.usage(.claude)))
    XCTAssertTrue(reasons.contains(.modelOptions(.claude)))
    XCTAssertEqual(runtime.policySignals.revision, start + 1)
    XCTAssertEqual(other.rootExhaustedStopBanner, banner)
  }

  func testNestedPolicyChangesCoalesceReasonsAndPrioritizeAdapterChanges() {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let start = runtime.policySignals.revision
    var reasons: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { reasons.append($0) }
    runtime.performBatchedFallbackPolicyChanges {
      runtime.notifyFallbackPolicyChanged(.modelOptions(.claude))
      runtime.notifyFallbackPolicyChanged(.adapterConfiguration([.codex]))
      runtime.performBatchedFallbackPolicyChanges {
        runtime.notifyFallbackPolicyChanged(.usage(.claude))
        runtime.notifyFallbackPolicyChanged(.adapterConfiguration([.claude]))
      }
      runtime.notifyFallbackPolicyChanged(.usage(.claude, isManual: true))
      runtime.notifyFallbackPolicyChanged(.usage(.claude))
      XCTAssertTrue(reasons.isEmpty)
      XCTAssertEqual(runtime.policySignals.revision, start)
    }
    XCTAssertEqual(
      reasons,
      [
        .adapterConfiguration([.claude, .codex]), .usage(.claude, isManual: true),
        .modelOptions(.claude),
      ])
    XCTAssertEqual(runtime.policySignals.revision, start + 1)
  }

  func testDormantClaudeChildRejectsEarlyUpdatesWhenQuotaVerificationFails() throws {
    try assertEarlyUpdatesDiscarded(adapterChanged: false)
  }

  func testDormantClaudeChildRejectsEarlyUpdatesWhenAdapterChanges() throws {
    try assertEarlyUpdatesDiscarded(adapterChanged: true)
  }

  func startDormantClaudeChild(in hub: HarnessHub) throws -> HarnessSession {
    hub.submitHuman(
      try Support.toolLine("Agent", ["agent": "worker", "cli": "claude", "prompt": "初回"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionById["s2"]?.process == HarnessProcessState.none
      }, timeout: Support.timeout, "子セッションの自動休止")
    return try XCTUnwrap(hub.sessionById["s2"])
  }

  private func assertEarlyUpdatesDiscarded(adapterChanged: Bool) throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    let store = runtime.conversationStore
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let script = try makeClaudeDefaultQuotaScript()
    let gate = TestScratch.caseDir.appendingPathComponent("resume-quota")
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    var args = ["Sonnet 4.6", reset, "10"]
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            if kind == .claude { return HarnessAdapterCommand(executable: script, arguments: args) }
            return try await Support.fakeLauncher()(kind)
          }, contextProvider: provider))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    world.install(on: hub)
    let child = try startDormantClaudeChild(in: hub)
    args = ["Opus 4.6", reset, "100", gate.path, adapterChanged ? "early-stale" : "early"]
    world.exhaust(.claude)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "再開"]))
    pumpMain(
      until: {
        Probe.isWaitingRecovery(hub, "s2") && Support.outcomeCount(in: hub, sessionId: "s1") >= 3
      }, timeout: Support.timeout, "親の再開依頼の完了と子の回復待ち")
    let saved = try store.loadConversation(id: hub.conversationId)
    hub.recoveryServices.timing.claudeQuotaVerifyTimeout = Support.timeout * 4
    let quota = runtime.usageStore.quota(for: .claude)
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(until: { FileManager.default.fileExists(atPath: gate.path) }, "再開時の利用枠取得")
    if adapterChanged {
      world.exhaust(.claude)
      runtime.notifyFallbackPolicyChanged(.adapterConfiguration([.claude]))
    } else {
      try FileManager.default.removeItem(at: gate)
    }
    pumpMain(until: { child.pumpTask == nil }, timeout: Support.timeout, "未確定の接続の破棄")
    let sonnet = claudeDefaultChoice("Sonnet 4.6")
    XCTAssertEqual(child.process, .none)
    XCTAssertEqual(child.latestModelChoice, sonnet)
    XCTAssertEqual(child.currentModel, "default")
    XCTAssertEqual(registry.cachedModelChoice(for: .claude), sonnet)
    XCTAssertEqual(store.modelChoice(for: .claude), sonnet)
    XCTAssertEqual(try store.loadConversation(id: hub.conversationId), saved)
    XCTAssertEqual(runtime.usageStore.quota(for: .claude), quota)
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    XCTAssertEqual(world.pendingTimers.count, 1)
  }

  private func waitingHub(
    _ name: String, behavior: String, in runtime: HarnessRuntime, script: String,
    recordLaunch: @escaping (String) throws -> Void
  ) throws -> (HarnessHub, HarnessFallbackWorld) {
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .codex, model: "fake-small",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            try recordLaunch(name)
            return HarnessAdapterCommand(
              executable: script, arguments: [name, reset, "100", "", behavior])
          }))
    }
    let world = installSharedQuota(on: hub, in: runtime)
    world.exhaust(.codex)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "回復待ちへの移行")
    hub.recordModelChoice(
      claudeDefaultChoice(name), from: .init(kind: .claude, customAdapterCommand: nil),
      isRecoveryVerification: true)
    return (hub, world)
  }

  func testDifferentClaudeQuotasStopAfterOneRoundAndAllowTimerAndReservationChanges() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    publishExhaustion("plan", in: runtime)
    var launches: [String] = []
    let recordLaunch: (String) throws -> Void = { name in
      launches.append(name)
      guard launches.count <= 5 else { throw HarnessAdapterError.adapterNotInstalled(.claude) }
    }
    let script = try makeClaudeDefaultQuotaScript()
    let (opus, first) = try waitingHub(
      "Opus 4.6", behavior: "opus", in: runtime, script: script, recordLaunch: recordLaunch)
    let (sonnet, second) = try waitingHub(
      "Sonnet 4.6", behavior: "sonnet", in: runtime, script: script, recordLaunch: recordLaunch)
    func waitForIdle() {
      pumpMain(
        until: { opus.rootSession.pumpTask == nil && sonnet.rootSession.pumpTask == nil },
        timeout: Support.timeout, "両会話の再確認の完了")
    }
    let forward = try XCTUnwrap(registry.onQuotaModelHintsChanged)
    var targets: [Set<ObjectIdentifier>] = []
    registry.onQuotaModelHintsChanged = { kind, ids in
      targets.append(ids)
      forward(kind, ids)
    }
    publishExhaustion("seven_day_sonnet", in: runtime)
    waitForIdle()
    guard launches == ["Opus 4.6", "Sonnet 4.6"] else {
      return XCTFail("使用量の通知による両会話の起動順と回数が不正です。\(launches)")
    }
    XCTAssertEqual(targets, [[], []])
    XCTAssertEqual(opus.rootSession.recoveryWait?.backoffStep, 0)
    XCTAssertEqual(sonnet.rootSession.recoveryWait?.backoffStep, 0)
    first.fireLatestTimer()
    waitForIdle()
    XCTAssertEqual(launches, ["Opus 4.6", "Sonnet 4.6", "Opus 4.6"])
    XCTAssertEqual(opus.rootSession.recoveryWait?.backoffStep, 1)
    second.reserved = [HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_sonnet")]
    sonnet.handleFallbackPolicyChange(.config(.reservedPools))
    second.reserved.removeAll()
    sonnet.handleFallbackPolicyChange(.config(.reservedPools))
    waitForIdle()
    XCTAssertEqual(launches, ["Opus 4.6", "Sonnet 4.6", "Opus 4.6", "Sonnet 4.6", "Opus 4.6"])
    XCTAssertEqual(targets, [[], [], [], [], []])
    XCTAssertEqual(first.pendingTimers.count, 1)
    XCTAssertEqual(second.pendingTimers.count, 1)
  }
}
