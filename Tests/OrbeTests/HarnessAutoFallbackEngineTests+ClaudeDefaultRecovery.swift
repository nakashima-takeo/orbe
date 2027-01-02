import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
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
    registry: HarnessHubRegistry
  ) {
    world.install(on: hub)
    hub.fallbackLaunchContextProvider = { [weak hub] in
      let base = world.context
      let policy = HarnessFallbackPolicyContext(
        threshold: base.policy.threshold,
        overagePolicy: base.policy.overagePolicy,
        reservedPools: base.policy.reservedPools,
        quotasByKind: base.policy.quotasByKind,
        adapterStatuses: base.policy.adapterStatuses,
        modelHints: registry.quotaModelHints(preferredHub: hub),
        now: base.policy.now)
      return HarnessFallbackLaunchContext(config: base.config, policy: policy)
    }
    hub.onUsageSignal = { signal in
      guard case .quotaStatusUpdated(kind: .claude, let status, _) = signal else { return }
      let normalized = HarnessQuotaNormalizationResult(acpStatus: status, kind: .claude)
      world.quotas[.claude] = HarnessCLIQuota(
        kind: .claude, state: .loaded, pools: normalized.pools, updatedAt: world.now,
        isRefreshing: false, overage: normalized.overage)
      registry.onUsageSignal?(signal)
    }
  }

  func testClaudeDefaultRecoveryVerifierRecordsModelCacheAndAbandonsWhenWeeklyPoolExhausted() throws
  {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let opusReset = HarnessFallbackFixtures.now.addingTimeInterval(900)
    let resetText = iso8601String(opusReset)
    let script = try makeClaudeDefaultQuotaScript()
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
          store: store, onModelChoiceUpdated: { recordedChoices.append(($0.kind, $1)) }))
    }
    defer { Support.shutdown(hub) }

    let world = HarnessFallbackWorld(
      chain: [Support.fake(.codex), Support.fake(.claude, "default")])
    world.modelHints = HarnessQuotaModelHints(claudeDefaultDescription: "Sonnet 4.6")
    world.install(on: hub)
    hub.onUsageSignal = { signal in
      guard case .quotaStatusUpdated(kind: .claude, let status, _) = signal else { return }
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
    pumpMain(until: { hub.rootSession.pumpTask == nil }, timeout: Support.timeout, "裏取りの完了")

    let opus = claudeDefaultChoice("Opus 4.6")
    XCTAssertEqual(store.modelChoice(for: .claude), opus)
    XCTAssertTrue(recordedChoices.contains { $0.0 == .claude && $0.1 == opus })
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say 待機"], "受信箱を変えない")
    XCTAssertEqual(try store.loadConversation(id: hub.conversationId), savedBefore)

    let pools = try XCTUnwrap(world.quotas[.claude]?.pools)
    world.quotas[.claude] = HarnessFallbackFixtures.quota(
      .claude, pools: pools + [HarnessFallbackFixtures.pool("seven_day_sonnet", weekly: 100)])
    try assertOpusWaitSurvivesPolicyChanges(hub, world: world, opusReset: opusReset)
  }

  func testModelOptionsChangeReevaluatesRecoveryWaitWhenClaudeDefaultHintChanges() throws {
    let script = try makeClaudeDefaultQuotaScript()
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
    let script = try makeClaudeDefaultQuotaScript()
    var claudeLaunchCount = 0
    var claudeDescription = "Sonnet 4.6"
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let hub = try openRegistryCodexHub(
      in: registry, script: script, resetText: resetText, contextProvider: provider,
      claudeDescription: {
        claudeLaunchCount += 1
        return claudeDescription
      })
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.codex), Support.fake(.claude, "default")])
    installRegistryWorld(world, on: hub, registry: registry)

    hub.submitHuman(
      try Support.toolLine("Agent", ["agent": "worker", "cli": "claude", "prompt": "child-done"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout, "休止中 claude 子の作成")
    XCTAssertEqual(hub.modelChoice(forSession: "s2"), claudeDefaultChoice("Sonnet 4.6"))
    claudeDescription = "Opus 4.6"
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
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(store.modelChoice(for: .claude), claudeDefaultChoice("Opus 4.6"))
    try assertOpusWaitSurvivesPolicyChanges(hub, world: world, opusReset: opusReset)
    XCTAssertEqual(claudeLaunchCount, 2)
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say 待機"])
    XCTAssertEqual(hub.modelChoice(forSession: "s2"), claudeDefaultChoice("Sonnet 4.6"))

    claudeDescription = "Haiku 4.5"
    assertRecoveryAfterCacheRefresh(hub, registry: registry, description: claudeDescription)
    XCTAssertEqual(claudeLaunchCount, 3)
  }

  private func assertRecoveryAfterCacheRefresh(
    _ hub: HarnessHub, registry: HarnessHubRegistry, description: String
  ) {
    registry.broadcastFallbackPolicyChange(.adapterConfiguration([.claude]))
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Opus 4.6")
    XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
    registry.onQuotaModelHintsChanged = { [weak registry] kind, ids in
      registry?.broadcastFallbackPolicyChange(.modelOptions(kind), targetHubIds: ids)
    }
    XCTAssertEqual(
      registry.commitModelCache(
        kind: .claude, choice: claudeDefaultChoice(description), origin: .acp), .saved)
    XCTAssertEqual(
      hub.rootSession.recoveryWait?.pendingProbe, .policyChange(.init(.modelOptions(.claude))))
    Support.waitForOutcomes(in: hub, atLeast: 3)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.claude])
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, description)
  }

  private func assertOpusWaitSurvivesPolicyChanges(
    _ hub: HarnessHub, world: HarnessFallbackWorld, opusReset: Date
  ) throws {
    let wait = try XCTUnwrap(hub.rootSession.recoveryWait)
    let claudeCandidate = try XCTUnwrap(wait.detail.candidates.first { $0.kind == .claude })
    XCTAssertEqual(
      claudeCandidate.reason,
      .quotaExhausted(poolLabel: "Opus 7d", resetAtMs: opusReset.millisSince1970))
    XCTAssertEqual(wait.detail.earliestRecoveryAt, opusReset)
    XCTAssertEqual(wait.nextProbeAt, opusReset.addingTimeInterval(5))
    XCTAssertEqual(world.pendingTimers.map(\.fireAt), [opusReset.addingTimeInterval(5)])
    XCTAssertEqual(wait.baselineUsable[Support.fake(.claude, "default").key], false)
    XCTAssertFalse(wait.excludedUntilTimer.contains(Support.fake(.claude, "default").key))
    let changes: [HarnessFallbackPolicyChangeReason] = [
      .usage(.codex), .settings, .adapterConfiguration([.codex]), .usage(.codex), .settings,
    ]
    for change in changes {
      hub.handleFallbackPolicyChange(change)
      XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
      pumpMain(until: { hub.rootSession.pumpTask == nil }, timeout: Support.timeout, "再判定の完了")
      let current = try XCTUnwrap(hub.rootSession.recoveryWait)
      XCTAssertEqual(current.nextProbeAt, wait.nextProbeAt)
      XCTAssertEqual(current.baselineUsable, wait.baselineUsable)
      XCTAssertEqual(current.detail, wait.detail)
      XCTAssertEqual(world.pendingTimers.map(\.fireAt), [wait.nextProbeAt])
    }
  }

  func testClaudeDefaultRecoveryStopsImmediatelyWhenVerifiedOpusPoolIsOnlyReserved() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let resetText = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let script = try makeClaudeDefaultQuotaScript()
    let otherHub = try Support.awaitMain {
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

    let opus = HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")
    world.reserved = [
      HarnessQuotaPoolKey(kind: .codex, poolId: HarnessQuotaPool.codexBasePoolId),
      opus,
    ]
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(until: { hub.rootExhaustedStopBanner != nil }, timeout: Support.timeout, "温存のみで即時確定")

    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Opus 4.6")
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: otherHub).claudeDefaultDescription, "Sonnet 4.6")
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    let banner = try XCTUnwrap(hub.rootExhaustedStopBanner)
    XCTAssertEqual(banner.candidates.map(\.reason), [.poolReserved, .poolReserved])
    XCTAssertEqual(Probe.exhaustedLogs(hub).last?.mode, .stopped)
    XCTAssertEqual(recovered.map(\.shown), ["!say 温存停止"])
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    XCTAssertEqual(hub.rootSession.kind, .codex)

    try assertVerifiedChoiceUntilBannerDismissal(
      hub, world: world, registry: registry, banner: banner, reserved: opus)
  }

  private func assertVerifiedChoiceUntilBannerDismissal(
    _ hub: HarnessHub, world: HarnessFallbackWorld, registry: HarnessHubRegistry,
    banner: HarnessFallbackExhaustedDetail, reserved: HarnessQuotaPoolKey
  ) throws {
    hub.handleFallbackPolicyChange(.usage(.codex))
    XCTAssertEqual(hub.rootExhaustedStopBanner, banner)
    let live = try XCTUnwrap(registry.liveModelChoice(for: .claude))
    XCTAssertEqual(
      registry.commitModelCache(kind: .claude, choice: live, origin: .acp),
      .preservedAuthoritative)
    hub.handleFallbackPolicyChange(.settings)
    XCTAssertEqual(hub.rootExhaustedStopBanner, banner)
    world.reserved.remove(reserved)
    hub.handleFallbackPolicyChange(.config(.reservedPools))
    XCTAssertNil(hub.rootExhaustedStopBanner)
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
    hub.showRootExhaustedStopBanner(banner)
    hub.recordModelChoice(
      claudeDefaultChoice("Opus 4.6"), from: .init(kind: .claude, customAdapterCommand: nil),
      isRecoveryVerification: true)
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Opus 4.6")
    hub.submitHuman("!say 再開")
    XCTAssertNil(hub.rootExhaustedStopBanner)
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
  }
}
