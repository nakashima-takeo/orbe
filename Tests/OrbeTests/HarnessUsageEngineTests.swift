import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 本物の `orbe-fake-acp` 越しに、会話単位のコンテキスト使用量・使用量通知の発火時機・ライブ接続での使用量取得・
/// アダプタ管理との排他を守る。
///
/// 壊れると何が起きるか: コストが途中更新で消える、親ハンドオフ後も旧 CLI の使用量が残る。会話の登録前に
/// 接続通知が出てライブ接続を借りられない。応答しない `quota/status` で会話が止まる。使用量取得中のアダプタが
/// 旧世代回収で削除される。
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

  /// `usage_update` は使用量を更新して通知し、`cost` を省略した更新では直前のコストを保持する。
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

  /// `quota` 対応の親は `.active` 昇格直後に接続通知を出し、ターン完了・使用量通知・`claude` の rateLimit を
  /// 使用量ストアへ転送する。非対応の CLI は接続通知を出さず、`claude` 以外の rateLimit は転送しない。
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

  /// 親ハンドオフは旧 CLI の使用量を消して通知し、新しい親が `quota` 対応なら接続通知を出す。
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

  /// 稼働中の `quota` 対応接続から使用率を取得し、未接続時取得を起こさない。応答しない `quota/status` は
  /// 上限時間で取り消され、会話は続けられる。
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

  /// ストリームは表示中セッションの使用量だけを示し、別セッションの変化では表示を変えない。
  /// 表示セッションを切り替えると、そのセッションの値に追従する。会話がライブでなくなると使用量を示さない。
  func testStreamProjectsDisplayedSessionContextUsage() throws {
    let usageS1 = HarnessContextUsage(usedTokens: 1000, contextWindowSize: 200000, cost: nil)
    let usageS2 = HarnessContextUsage(usedTokens: 5000, contextWindowSize: 400000, cost: nil)
    let preview = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [
        HarnessStreamSessionSummary(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "claude-opus-4-6", state: .working, isConnected: true),
        HarnessStreamSessionSummary(
          id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "worker", roleSource: .user,
          model: "gpt-5.4-codex", state: .idle, isConnected: true),
      ],
      contextUsageBySession: ["s1": usageS1, "s2": usageS2])
    XCTAssertEqual(preview.displayedContextUsage, usageS1)
    preview.inspectSession("s2")
    XCTAssertEqual(preview.displayedContextUsage, usageS2)

    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions()) }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(), binding: .fresh())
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

  /// 使用量取得中の CLI はアダプタ管理から使用中に見え、取得が終わると解放される。終了待ちの対象にも入る。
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
}
