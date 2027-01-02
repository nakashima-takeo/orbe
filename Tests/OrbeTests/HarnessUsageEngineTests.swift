import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessUsageEngineTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private static let codexQuotaJSON =
    #"{"pools":[{"poolId":"codex","state":"available","meters":["#
    + #"{"meterId":"primary","usedPercent":30,"window":"PT5H"},"#
    + #"{"meterId":"secondary","usedPercent":70,"window":"P7D"}]}]}"#

  private func openRegistry() -> (HarnessConversationStore, HarnessHubRegistry) {
    let store = HarnessConversationStore.open()
    return (store, HarnessHubRegistry(store: store))
  }

  func testContextUsageFollowsUpdatesAndKeepsOmittedCost() throws {
    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions()) }
    defer { Support.shutdown(hub) }
    var changes: [HarnessContextUsage?] = []
    _ = hub.addObserver { event in
      if case .contextUsageChanged("s1", let usage) = event { changes.append(usage) }
    }
    XCTAssertNil(hub.contextUsage(forSession: "s1"))

    hub.submitHuman("!usage 1000 200000 0.25")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let cost = HarnessContextCost(amount: 0.25, currency: "USD")
    XCTAssertEqual(
      hub.contextUsage(forSession: "s1"),
      HarnessContextUsage(usedTokens: 1000, contextWindowSize: 200000, cost: cost))

    hub.submitHuman("!usage 3000 200000")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(
      hub.contextUsage(forSession: "s1"),
      HarnessContextUsage(usedTokens: 3000, contextWindowSize: 200000, cost: cost),
      "cost 省略の更新は直前のコストを保持する")
    XCTAssertEqual(changes.count, 2)
  }

  func testRegistryForwardsUsageSignalsAfterActivation() throws {
    let (store, registry) = openRegistry()
    defer { store.close() }
    defer { Support.shutdownAll(registry) }
    var signals: [HarnessUsageSignal] = []
    registry.onUsageSignal = { signals.append($0) }
    let launcher = Support.fakeLauncher(argsByKind: [
      .claude: ["--quota-json", HarnessACPConnectionTests.planQuotaJSON]
    ])

    let claudeHub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    XCTAssertEqual(signals, [.quotaCapableSessionConnected(kind: .claude)])
    XCTAssertNotNil(registry.activeQuotaCapableConnection(for: .claude))

    signals.removeAll()
    claudeHub.submitHuman("!claude-rate-limit five_hour 0.3 1900000000\n!quota-push {\"pools\":[]}")
    Support.waitForOutcomes(in: claudeHub, atLeast: 1)
    pumpMain(until: { signals.count >= 3 })
    XCTAssertEqual(
      signals,
      [
        .claudeRateLimitReceived(
          HarnessACPClaudeRateLimit(
            rateLimitType: "five_hour", status: .ok, utilization: 0.3,
            resetsAt: Date(timeIntervalSince1970: 1_900_000_000))),
        .quotaStatusUpdated(kind: .claude, status: HarnessACPQuotaStatus(pools: [])),
        .turnCompleted(kind: .claude, isRoot: true),
      ])

    signals.removeAll()
    let codexHub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .codex, launcher: launcher))
    }
    XCTAssertNil(registry.activeQuotaCapableConnection(for: .codex))
    codexHub.submitHuman("!claude-rate-limit five_hour 0.3 1900000000")
    Support.waitForOutcomes(in: codexHub, atLeast: 1)
    XCTAssertEqual(signals, [.turnCompleted(kind: .codex, isRoot: true)])
  }

  func testParentHandoffClearsContextUsageAndAnnouncesNewQuotaConnection() throws {
    let (store, registry) = openRegistry()
    defer { store.close() }
    defer { Support.shutdownAll(registry) }
    var signals: [HarnessUsageSignal] = []
    registry.onUsageSignal = { signals.append($0) }
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--quota-json", Self.codexQuotaJSON]])
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    hub.submitHuman("!usage 1000 200000 0.25")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertNotNil(hub.contextUsage(forSession: "s1"))
    var changes: [HarnessContextUsage?] = []
    _ = hub.addObserver { event in
      if case .contextUsageChanged("s1", let usage) = event { changes.append(usage) }
    }

    signals.removeAll()
    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-large"), origin: .manual)
    }
    XCTAssertEqual(result, .switched(kind: .codex, model: "fake-large"))
    XCTAssertNil(hub.contextUsage(forSession: "s1"))
    XCTAssertEqual(changes, [nil])
    XCTAssertEqual(signals, [.quotaCapableSessionConnected(kind: .codex)])
    XCTAssertNotNil(registry.activeQuotaCapableConnection(for: .codex))
  }

  func testUsageStoreReadsLiveQuotaAndTimesOutWithoutBreakingConversation() throws {
    let (store, registry) = openRegistry()
    defer { store.close() }
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessUsageProvider()
    let usage = HarnessUsageStore(
      provider: provider,
      configuration: HarnessUsageStore.Configuration(
        autoRefreshTTL: 300, failedRetryCooldown: 30, turnEndLiveCooldown: 15,
        turnEndStandaloneCooldown: 60, liveQuotaTimeout: 0.3, standaloneProbeTimeout: 10))
    usage.liveQuotaConnection = { [weak registry] in registry?.activeQuotaCapableConnection(for: $0)
    }
    registry.onUsageSignal = { [weak usage] in usage?.handleSignal($0) }
    let launcher = Support.fakeLauncher(argsByKind: [
      .codex: ["--quota-json", Self.codexQuotaJSON],
      .claude: ["--quota-json", HarnessACPConnectionTests.planQuotaJSON, "--quota-hang"],
    ])

    _ = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .codex, launcher: launcher))
    }
    pumpMain(until: { usage.quota(for: .codex).state == .loaded && !usage.isAnyRefreshing })
    let pool = try XCTUnwrap(usage.quota(for: .codex).pools.first)
    XCTAssertEqual(pool.id, "codex")
    XCTAssertEqual(pool.fiveHour?.usedPercent, 30)
    XCTAssertEqual(pool.weekly?.usedPercent, 70)

    let claudeHub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    pumpMain(until: { usage.quota(for: .claude).state == .unavailable && !usage.isAnyRefreshing })
    XCTAssertEqual(provider.callCount, 0, "ライブ接続があれば未接続時取得を起こさない")
    claudeHub.submitHuman("!say 継続")
    Support.waitForOutcomes(in: claudeHub, atLeast: 1)
    XCTAssertTrue(Support.messages(in: claudeHub, sessionId: "s1").contains("継続"))
  }

  func testStreamProjectsDisplayedSessionContextUsage() throws {
    let usageS1 = HarnessContextUsage(usedTokens: 1000, contextWindowSize: 200000, cost: nil)
    let usageS2 = HarnessContextUsage(usedTokens: 5000, contextWindowSize: 400000, cost: nil)
    let preview = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [
        HarnessStreamSessionSummary(
          id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
          model: "claude-opus-4-6", state: .working),
        HarnessStreamSessionSummary(
          id: "s2", seq: 2, kind: .codex, parentId: "s1", agent: "worker", agentSource: .user,
          model: "gpt-5.4-codex", state: .idle),
      ],
      contextUsageBySession: ["s1": usageS1, "s2": usageS2])
    XCTAssertEqual(preview.displayedContextUsage, usageS1)
    preview.inspectSession("s2")
    XCTAssertEqual(preview.displayedContextUsage, usageS2)

    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions()) }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, binding: .fresh())
    let stream = HarnessStreamModel(body: body)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    XCTAssertNil(stream.displayedContextUsage)

    hub.submitHuman("!usage 2000 100000")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { stream.displayedContextUsage?.usedTokens == 2000 })
    stream.handleHubEvent(.contextUsageChanged(sessionId: "s9", usage: usageS2))
    XCTAssertEqual(stream.displayedContextUsage?.usedTokens, 2000, "別セッションの変化は表示に反映しない")

    hub.submitHuman("!crash 1 boom")
    pumpMain(until: {
      if case .failed = body.binding { return true }
      return false
    })
    XCTAssertNil(stream.displayedContextUsage, "終了した会話の使用量は示さない")
  }

  func testRuntimeTreatsStandaloneProbeAsAdapterInUse() {
    let provider = StubHarnessUsageProvider()
    let gate = AsyncGate()
    provider.gates.set([gate])
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }

    XCTAssertFalse(runtime.adapterManager.isKindInUse(.agy))
    runtime.usageStore.refresh(kinds: [.agy])
    pumpMain(until: { gate.hasEntered })
    XCTAssertTrue(runtime.adapterManager.isKindInUse(.agy))
    XCTAssertTrue(runtime.needsDeferredShutdown)

    gate.release()
    pumpMain(until: { !runtime.usageStore.hasActiveProbes })
    XCTAssertFalse(runtime.adapterManager.isKindInUse(.agy))
  }

  func testPopoverRefreshNotifiesPolicyOncePerKindEvenWithUnchangedClaudeQuota() {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let store = runtime.usageStore
    let target = HarnessUsageTarget(
      readState: {
        .init(activeKind: .claude, activeModel: "default", contextUsage: nil, location: nil)
      }, usageStore: store, previewNow: nil)
    let popover = HarnessUsagePopoverModel(workspaceId: UUID(), tabId: 1, target: target)
    var reasons: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { reasons.append($0) }
    var contentChanges: [HarnessAgentKind] = []
    _ = store.addChangeObserver { contentChanges.append($0) }

    for _ in 0..<2 {
      reasons.removeAll()
      popover.refresh()
      pumpMain(until: { !store.isAnyRefreshing }, "手動更新の完了")
      XCTAssertEqual(reasons.count, HarnessAgentKind.allCases.count)
      for kind in HarnessAgentKind.allCases {
        XCTAssertTrue(reasons.contains(.usage(kind, isManual: true)))
      }
    }
    XCTAssertEqual(contentChanges.filter { $0 == .claude }, [.claude])
    reasons.removeAll()
    store.refresh(kinds: [.claude], force: true)
    XCTAssertTrue(reasons.isEmpty)
    XCTAssertFalse(provider.calls.get().contains { $0.kind == .claude })
    store.isAdapterMutating = { $0 == .codex }
    store.refresh(kinds: [.codex], isManual: true)
    XCTAssertEqual(reasons, [.usage(.codex, isManual: true)])
  }

  func testManualRefreshJoinsAutomaticFetchAndIgnoresCancelledResults() {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let store = runtime.usageStore
    let joined = AsyncGate()
    let cancelled = AsyncGate()
    provider.gates.set([joined, cancelled])
    store.refresh(kinds: [.codex])
    pumpMain(until: { joined.hasEntered })
    var reasons: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { reasons.append($0) }
    let refresh = store.refresh(kinds: [.codex], isManual: true)
    joined.release()
    Support.awaitMainVoid { await refresh.value }
    XCTAssertEqual(provider.callCount, 1)
    XCTAssertEqual(reasons, [.usage(.codex, isManual: true)])
    reasons.removeAll()
    let pending = store.refresh(kinds: [.codex], isManual: true)
    pumpMain(until: { cancelled.hasEntered })
    store.markTerminating()
    cancelled.release()
    Support.awaitMainVoid { await pending.value }
    store.refresh(kinds: [.claude], isManual: true)
    XCTAssertTrue(reasons.isEmpty)
  }
}

extension HarnessUsageEngineTests {
  func testAgyUsageNotificationsFollowTheWorkspaceWhereAConversationResumes() throws {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let saved = UUID()
    let current = UUID()
    let first = HarnessPromptLog(name: "saved")
    let second = HarnessPromptLog(name: "resumed")
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      let log = id == saved ? first : second
      layer[SettingKeys.harnessAdapterCommandAgy] =
        "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model gemini-pro "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      return EffectiveSettings(layer)
    }
    let resumed = try resumeConversation(in: runtime, saved: saved, current: current)
    let other = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: saved, model: "gemini-pro")
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy, "gemini-pro")])
    try runtime.configStore.setGlobalFallbackPriority(world.chain)
    runtime.usageStore.now = { world.now }
    provider.outcomes.set([
      .agy: .loaded(
        pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: 60)], overage: nil)
    ])
    for hub in [resumed, other] {
      world.installTimer(on: hub)
      Support.awaitMainVoid { await hub.recoveryServices.refreshUsage([.agy]) }
      hub.submitHuman("!say 回復")
      pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(hub) })
    }
    world.now += 61
    provider.outcomes.set([
      .agy: .loaded(pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 10)], overage: nil)
    ])
    Support.awaitMainVoid { await resumed.recoveryServices.refreshUsage([.agy]) }
    Support.waitForOutcomes(in: resumed, atLeast: 2)
    XCTAssertEqual(second.texts, ["!say 回復"])
    XCTAssertEqual(first.texts, ["!say 初回"])
    XCTAssertTrue(HarnessAutoFallbackProbe.isWaitingRecovery(other))
    Support.awaitMainVoid { await other.recoveryServices.refreshUsage([.agy]) }
    Support.waitForOutcomes(in: other, atLeast: 1)
    XCTAssertEqual(first.texts, ["!say 初回", "!say 回復"])
    XCTAssertEqual(second.texts, ["!say 回復"])
  }

  private func resumeConversation(in runtime: HarnessRuntime, saved: UUID, current: UUID) throws
    -> HarnessHub
  {
    let registry = runtime.hubRegistry
    let commands = HarnessAgyConversationCommands()
    let original = try commands.open(in: runtime, workspace: saved, model: "gemini-pro")
    original.submitHuman("!say 初回")
    Support.waitForOutcomes(in: original, atLeast: 1)
    Support.shutdownAll(registry)
    return try Support.awaitMain {
      try await registry.openResumed(
        conversationId: original.conversationId,
        options: HarnessHubResumeOptions(
          adapterLauncher: runtime.makeAdapterLauncher {
            runtime.effectiveSettingsForWorkspace(current)
          },
          contextProvider: TrustingContextProvider(),
          contextWorkspaceId: current, relayBinaryPath: HarnessTestSupport.orbeMcpPath))
    }
  }
}
