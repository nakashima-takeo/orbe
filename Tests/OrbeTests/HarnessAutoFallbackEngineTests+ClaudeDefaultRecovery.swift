import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func makeClaudeDefaultQuotaScript(
    desc: String = "Opus 4.6",
    opusResetISO8601: String = "2099-01-01T00:00:00Z"
  ) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "claude_default_verify_acp.py",
      body: """
        import json, sys
        desc, opus_reset = sys.argv[1], sys.argv[2]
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
        def send(obj): print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}, "quota": {}}
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"protocolVersion": 1, "agentCapabilities": caps}})
          elif m in ("session/new", "session/resume"):
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"sessionId": "s-cl", "configOptions": opts}})
          elif m == "session/set_config_option":
            send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
          elif m == "quota/status":
            send({"jsonrpc": "2.0", "id": mid, "result": quota})
          elif m == "session/prompt":
            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        """)
  }

  func iso8601String(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
  }

  func claudeDefaultChoice(_ description: String) -> HarnessModelChoice {
    HarnessModelChoice(
      configId: "model",
      currentValue: "default",
      options: [
        HarnessACPSelectOption(value: "default", name: "Default", description: description),
        HarnessACPSelectOption(value: "claude-sonnet-4-6", name: "Sonnet 4.6"),
      ])
  }

  func openRegistryCodexHub(
    in registry: HarnessHubRegistry,
    script: String,
    resetText: String,
    opusUsed: String = "100",
    contextProvider: HarnessContextProvider = TrustingContextProvider(),
    claudeDescription: @escaping @MainActor () -> String = { "Opus 4.6" }
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            return HarnessAdapterCommand(
              executable: script, arguments: [claudeDescription(), resetText, opusUsed])
          },
          contextProvider: contextProvider))
    }
  }

  func installRegistryWorld(
    _ world: HarnessFallbackWorld,
    on hub: HarnessHub,
    registry: HarnessHubRegistry,
    onPolicyFetch: (() -> Void)? = nil
  ) {
    world.install(on: hub)
    hub.fallbackLaunchContextProvider = {
      onPolicyFetch?()
      let base = world.context
      let policy = HarnessFallbackPolicyContext(
        threshold: base.policy.threshold,
        overagePolicy: base.policy.overagePolicy,
        reservedPools: base.policy.reservedPools,
        quotasByKind: base.policy.quotasByKind,
        adapterStatuses: base.policy.adapterStatuses,
        modelHints: registry.quotaModelHints(preferredHub: hub),
        now: base.policy.now)
      return HarnessFallbackLaunchContext(
        config: base.config, workspaceId: base.workspaceId, policy: policy)
    }
    hub.onUsageSignal = { signal in
      guard case .quotaStatusUpdated(kind: .claude, let status) = signal else { return }
      let normalized = HarnessQuotaNormalizationResult(acpStatus: status, kind: .claude)
      world.quotas[.claude] = HarnessCLIQuota(
        kind: .claude, state: .loaded, pools: normalized.pools, updatedAt: world.now,
        isRefreshing: false, overage: normalized.overage)
    }
  }

  func testClaudeDefaultRecoveryVerifierRecordsModelCacheAndAbandonsWhenWeeklyPoolExhausted() throws
  {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let opusReset = HarnessFallbackFixtures.now.addingTimeInterval(900)
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime]
    let resetText = iso.string(from: opusReset)
    let script = try makeClaudeDefaultQuotaScript(desc: "Opus 4.6", opusResetISO8601: resetText)
    var recordedChoices: [(HarnessAgentKind, HarnessModelChoice)] = []
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            kind == .claude
              ? HarnessAdapterCommand(executable: script, arguments: ["Opus 4.6", resetText])
              : try await Support.fakeLauncher()(kind)
          },
          store: store, onModelChoiceUpdated: { recordedChoices.append(($0, $1)) }))
    }
    defer { Support.shutdown(hub) }

    let world = HarnessFallbackWorld(
      chain: [Support.fake(.codex), Support.fake(.claude, "default")])
    world.modelHints = HarnessQuotaModelHints(claudeDefaultDescription: "Sonnet 4.6")
    world.install(on: hub)
    hub.onUsageSignal = { signal in
      guard case .quotaStatusUpdated(kind: .claude, let status) = signal else { return }
      let normalized = HarnessQuotaNormalizationResult(acpStatus: status, kind: .claude)
      world.quotas[.claude] = HarnessCLIQuota(
        kind: .claude, state: .loaded, pools: normalized.pools, updatedAt: world.now,
        isRefreshing: false, overage: normalized.overage)
    }

    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.codex, resetsIn: 3_600)
    world.exhaust(.claude, resetsIn: 3_600)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    let savedBefore = try store.loadConversation(id: hub.conversationId)

    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(
      until: { world.timers.count == 2 && world.pendingTimers.count == 1 },
      timeout: Support.timeout, "未回復の裏取りの後の再予約")

    XCTAssertEqual(
      store.modelChoice(for: .claude)?.options.first(where: { $0.value == "default" })?.description,
      "Opus 4.6", "裏取り接続の非空選択肢を共有キャッシュ DB へ記録する")
    XCTAssertTrue(
      recordedChoices.contains {
        $0.0 == .claude
          && $0.1.options.first(where: { $0.value == "default" })?.description == "Opus 4.6"
      })
    XCTAssertTrue(Probe.handoffs(hub).isEmpty, "新接続の Opus ヒントで局所評価し未回復として回収する")
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(hub.queuedHumanInputs, ["!say 待機"], "受信箱を変えない")
    XCTAssertEqual(try store.loadConversation(id: hub.conversationId), savedBefore)
  }

  func testModelOptionsChangeReevaluatesRecoveryWaitWhenClaudeDefaultHintChanges() throws {
    let script = try makeClaudeDefaultQuotaScript(
      desc: "Sonnet 4.6", opusResetISO8601: "2099-01-01T00:00:00Z")
    let (hub, world) = try startHub(
      kind: .codex, chain: [Support.fake(.codex), Support.fake(.claude, "default")],
      launcher: { kind in
        if kind == .claude {
          return HarnessAdapterCommand(
            executable: script, arguments: ["Sonnet 4.6", "2099-01-01T00:00:00Z"])
        }
        return try await Support.fakeLauncher()(kind)
      })
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.codex, resetsIn: 3_600)
    world.quotas[.claude] = HarnessFallbackFixtures.quota(
      .claude,
      pools: [
        HarnessFallbackFixtures.pool("plan", fiveHour: 10, resetsIn: 3_600),
        HarnessFallbackFixtures.pool("seven_day_opus", weekly: 100, resetsIn: 900),
      ])
    world.modelHints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    hub.submitHuman("!say 再判定")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    XCTAssertEqual(
      world.pendingTimers.map(\.fireAt), [world.now.addingTimeInterval(905)],
      "モデル別週間枠の回復時刻を次回再確認へ反映する")

    hub.handleFallbackPolicyChange(.modelOptions(.claude))
    XCTAssertNil(
      hub.rootSession.recoveryWait?.pendingProbe, "ヒント不変なら回復再判定を起こさない")

    world.modelHints = HarnessQuotaModelHints(claudeDefaultDescription: "Sonnet 4.6")
    hub.handleFallbackPolicyChange(.modelOptions(.claude))
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.claude])
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
  }

  func testClaudeDefaultRecoveryReflectsVerifiedOpusResetDespiteDormantClaudeChild() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let opusReset = HarnessFallbackFixtures.now.addingTimeInterval(900)
    let resetText = iso8601String(opusReset)
    let script = try makeClaudeDefaultQuotaScript(desc: "Opus 4.6", opusResetISO8601: resetText)
    var claudeLaunchCount = 0
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    let hub = try openRegistryCodexHub(
      in: registry, script: script, resetText: resetText, contextProvider: provider,
      claudeDescription: {
        claudeLaunchCount += 1
        return claudeLaunchCount == 1 ? "Sonnet 4.6" : "Opus 4.6"
      })
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.codex), Support.fake(.claude, "default")])
    world.roleChains = ["worker": [Support.fake(.claude, "default")]]
    installRegistryWorld(world, on: hub, registry: registry)

    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": "child-done"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout, "休止中 claude 子の作成")
    world.exhaust(.codex, resetsIn: 3_600)
    world.exhaust(.claude, resetsIn: 3_600)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(
      until: { world.timers.count == 2 && world.pendingTimers.count == 1 },
      timeout: Support.timeout, "Opus 週間枠リセット時刻での再予約")

    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
    XCTAssertEqual(
      store.modelChoice(for: .claude)?.options.first(where: { $0.value == "default" })?.description,
      "Opus 4.6")
    let wait = try XCTUnwrap(hub.rootSession.recoveryWait)
    let claudeCandidate = try XCTUnwrap(wait.detail.candidates.first { $0.kind == .claude })
    XCTAssertEqual(
      claudeCandidate.reason,
      .quotaExhausted(poolLabel: "Opus 7d", resetAtMs: opusReset.millisSince1970))
    XCTAssertEqual(wait.detail.earliestRecoveryAt, opusReset)
    XCTAssertEqual(wait.nextProbeAt, opusReset.addingTimeInterval(5))
    XCTAssertEqual(world.pendingTimers.map(\.fireAt), [opusReset.addingTimeInterval(5)])
    XCTAssertEqual(wait.baselineUsable[Support.fake(.claude, "default")], false)
    XCTAssertFalse(wait.excludedUntilTimer.contains(Support.fake(.claude, "default")))
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(hub.queuedHumanInputs, ["!say 待機"])
    XCTAssertEqual(
      hub.sessionById["s2"]?.currentModelChoice?.options.first(where: { $0.value == "default" })?
        .description, "Sonnet 4.6")
  }

  func testClaudeDefaultRecoveryStopsImmediatelyWhenVerifiedOpusPoolIsOnlyReserved() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let resetText = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let script = try makeClaudeDefaultQuotaScript(desc: "Opus 4.6", opusResetISO8601: resetText)
    _ = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude, model: "default",
          launcher: { _ in
            HarnessAdapterCommand(executable: script, arguments: ["Sonnet 4.6", resetText, "10"])
          }))
    }
    let hub = try openRegistryCodexHub(
      in: registry, script: script, resetText: resetText, opusUsed: "10")
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.codex), Support.fake(.claude, "default")])
    installRegistryWorld(world, on: hub, registry: registry)
    var recovered: [HarnessDelivery] = []
    _ = hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items }
    }

    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.codex, resetsIn: 3_600)
    world.exhaust(.claude, resetsIn: 3_600)
    hub.submitHuman("!say 温存停止")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    world.reserved = [
      HarnessQuotaPoolKey(kind: .codex, poolId: HarnessQuotaPool.codexBasePoolId),
      HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus"),
    ]
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(until: { hub.rootExhaustedStopBanner != nil }, timeout: Support.timeout, "温存のみで即時確定")

    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    XCTAssertEqual(
      hub.rootExhaustedStopBanner?.candidates.map(\.reason), [.poolReserved, .poolReserved])
    XCTAssertEqual(Probe.exhaustedLogs(hub).last?.mode, .stopped)
    XCTAssertEqual(recovered.map(\.shown), ["!say 温存停止"])
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    XCTAssertEqual(hub.rootSession.kind, .codex)
  }
}
