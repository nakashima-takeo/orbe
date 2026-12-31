import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class StubHarnessUsageProvider: HarnessUsageProvider, @unchecked Sendable {
  let outcomes = LockedBox<[HarnessAgentKind: HarnessUsageFetchOutcome]>([:])
  let calls = LockedBox<[(kind: HarnessAgentKind, command: String?)]>([])
  let gates = LockedBox<[AsyncGate]>([])
  let stopAllCount = LockedBox(0)
  let agyAdapters = LockedBox<[String?: HarnessAdapterCommand]>([:])
  private let resumeOnCancel: Bool

  var callCount: Int { calls.get().count }

  init(resumeOnCancel: Bool = true) {
    self.resumeOnCancel = resumeOnCancel
  }

  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessStandaloneQuotaResponse {
    let adapter = kind == .agy ? agyAdapter(for: customAdapterCommand) : nil
    let outcome = await fetch(kind, customAdapterCommand)
    return .init(outcome: outcome, adapterCommand: adapter)
  }

  func agyAdapter(for customCommand: String?) -> HarnessAdapterCommand? {
    agyAdapters.get()[customCommand] ?? Self.resolveAgyAdapter(customCommand)
  }

  static func resolveAgyAdapter(_ customCommand: String?) -> HarnessAdapterCommand? {
    let resolver = HarnessAdapterResolver()
    return try? resolver.resolveCommand(
      for: .agy, customCommand: customCommand, path: resolver.pathProvider())
  }

  private func fetch(
    _ kind: HarnessAgentKind, _ customAdapterCommand: String?
  ) async -> HarnessUsageFetchOutcome {
    calls.mutate { $0.append((kind, customAdapterCommand)) }
    let gate = gates.mutate { $0.isEmpty ? nil : $0.removeFirst() }
    if let gate {
      guard await gate.wait(resumeOnCancel: resumeOnCancel) else { return .failed }
    }
    return outcomes.get()[kind] ?? .unavailable
  }

  func fetchAgyQuota(_ usage: HarnessAgyUsageCommand) async -> HarnessUsageFetchOutcome {
    await fetch(.agy, usage.customAdapterCommand)
  }

  func signalImmediateStopAll() {
    stopAllCount.mutate { $0 += 1 }
  }
}

@MainActor
final class HarnessUsageStoreTests: OrbeTestCase {
  static let agyAdapter = HarnessAdapterCommand(executable: "agy", arguments: ["acp"])
  var uptime: TimeInterval = 1_000
  let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
  var wallClock = Date(timeIntervalSince1970: 1_800_000_000)

  func makeStore(_ provider: StubHarnessUsageProvider) -> HarnessUsageStore {
    let store = HarnessUsageStore(provider: provider)
    store.monotonicNow = { [unowned self] in uptime }
    store.now = { [unowned self] in wallClock }
    provider.agyAdapters.set([nil: Self.agyAdapter])
    store.agyAdapterCommandProvider = { provider.agyAdapter(for: $0) }
    return store
  }

  func pool(
    _ id: String,
    used: Double = 0.5,
    resetsAt: Date? = nil
  ) -> HarnessQuotaPool {
    HarnessQuotaPool(
      id: id, label: nil,
      fiveHour: HarnessQuotaWindow(usedFraction: used, resetsAt: resetsAt, status: nil),
      weekly: nil)
  }

  func finish(
    _ task: Task<Void, Never>?, file: StaticString = #filePath, line: UInt = #line
  ) {
    guard let task else { return }
    HarnessEngineTestSupport.awaitMainVoid(file: file, line: line) { await task.value }
  }

  func testManualRefreshLoadsAndStaleAutoRespectsTTL() {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini")], overage: nil)])
    let store = makeStore(provider)

    finish(store.refresh(kinds: [.agy]))
    XCTAssertEqual(store.quota(for: .agy).state, .loaded)
    XCTAssertEqual(store.quota(for: .agy).pools.map(\.id), ["gemini"])
    XCTAssertFalse(store.quota(for: .agy).isRefreshing)
    XCTAssertEqual(store.quota(for: .agy).updatedAt, wallClock)

    uptime += 299
    XCTAssertNil(store.refreshIfStale(kinds: [.agy]), "TTL 内は取得しない")
    XCTAssertEqual(provider.callCount, 1)

    uptime += 2
    finish(store.refreshIfStale(kinds: [.agy]))
    XCTAssertEqual(provider.callCount, 2, "TTL 経過後は自動更新で再取得する")
  }

  func testExpiredWindowTriggersAutoRefreshWithinTTL() {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([
      .codex: .loaded(pools: [pool("codex", resetsAt: baseDate + 60)], overage: nil)
    ])
    let store = makeStore(provider)
    finish(store.refresh(kinds: [.codex]))
    XCTAssertNil(store.refreshIfStale(kinds: [.codex]))

    wallClock = baseDate + 61
    finish(store.refreshIfStale(kinds: [.codex]))
    XCTAssertEqual(provider.callCount, 2)
  }

  func testUnavailableIsCachedAndFailureRetriesAfterCooldown() {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([.codex: .unavailable])
    let store = makeStore(provider)

    finish(store.refresh(kinds: [.codex]))
    XCTAssertEqual(store.quota(for: .codex).state, .unavailable)
    uptime += 100
    XCTAssertNil(store.refreshIfStale(kinds: [.codex]), "確定した未提供は TTL 内に再取得しない")

    provider.outcomes.set([.codex: .loaded(pools: [pool("codex")], overage: nil)])
    finish(store.refresh(kinds: [.codex]))
    XCTAssertEqual(store.quota(for: .codex).state, .loaded)

    provider.outcomes.set([.codex: .failed])
    finish(store.refresh(kinds: [.codex]))
    XCTAssertEqual(store.quota(for: .codex).state, .loaded, "一時失敗では既存の使用量を消さない")
    XCTAssertEqual(store.quota(for: .codex).pools.map(\.id), ["codex"])

    uptime += 29
    XCTAssertNil(store.refreshIfStale(kinds: [.codex]), "一時失敗から 30 秒以内は再試行しない")
    uptime += 2
    finish(store.refreshIfStale(kinds: [.codex]))
    XCTAssertEqual(provider.callCount, 4)
  }

  func testConcurrentRefreshCoalescesIntoOneProbe() {
    let provider = StubHarnessUsageProvider()
    let gate = AsyncGate()
    provider.gates.set([gate])
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini")], overage: nil)])
    let store = makeStore(provider)

    let first = store.refresh(kinds: [.agy])
    let second = store.refresh(kinds: [.agy])
    XCTAssertEqual(store.quota(for: .agy).state, .loading)
    XCTAssertTrue(store.isAnyRefreshing)
    pumpMain(until: { gate.hasEntered })
    XCTAssertEqual(provider.callCount, 1)

    gate.release()
    finish(first)
    finish(second)
    XCTAssertEqual(provider.callCount, 1)
    XCTAssertEqual(store.quota(for: .agy).state, .loaded)
    XCTAssertFalse(store.isAnyRefreshing)
  }

  func testDisconnectedClaudeSettlesSynchronouslyWithoutProbe() {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)

    store.refresh(kinds: [.claude])
    XCTAssertEqual(store.quota(for: .claude).state, .unavailable)
    XCTAssertFalse(store.quota(for: .claude).isRefreshing)
    XCTAssertEqual(provider.callCount, 0)

    store.handleSignal(
      .claudeRateLimitReceived(
        HarnessACPClaudeRateLimit(
          rateLimitType: "five_hour", status: .ok, utilization: 0.25, resetsAt: baseDate + 60)))
    store.refresh(kinds: [.claude])
    XCTAssertEqual(store.quota(for: .claude).state, .loaded, "未失効のキャッシュは残す")

    wallClock = baseDate + 61
    store.refresh(kinds: [.claude])
    XCTAssertEqual(store.quota(for: .claude).state, .unavailable, "失効した枠だけのキャッシュは捨てる")
    XCTAssertEqual(provider.callCount, 0)
  }

  func testAdapterMutationSkipsProbeWithoutLoadingState() {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    store.isAdapterMutating = { $0 == .codex }

    store.refresh(kinds: [.codex])
    XCTAssertEqual(store.quota(for: .codex).state, .idle)
    XCTAssertFalse(store.quota(for: .codex).isRefreshing)
    XCTAssertFalse(store.isKindInUse(.codex))
    XCTAssertEqual(provider.callCount, 0)

    store.invalidateAdapterConfiguration(for: .codex)
    XCTAssertEqual(provider.callCount, 0, "変更中は無効化後の再取得も起こさない")
  }

  func testInvalidateCancelsRunningProbeAndRefetchesWithNewCommand() {
    let provider = StubHarnessUsageProvider()
    let stale = AsyncGate()
    provider.gates.set([stale])
    provider.outcomes.set([.codex: .unavailable])
    let store = makeStore(provider)
    var command = "old-adapter"
    store.customAdapterCommandProvider = { _ in command }

    store.refresh(kinds: [.codex])
    pumpMain(until: { stale.hasEntered })
    XCTAssertTrue(store.isKindInUse(.codex))

    command = "new-adapter"
    provider.outcomes.set([.codex: .loaded(pools: [pool("codex")], overage: nil)])
    store.invalidateAdapterConfiguration(for: .codex)
    pumpMain(until: { provider.callCount == 2 && !store.isAnyRefreshing })
    pumpMain(until: { !store.isKindInUse(.codex) })

    XCTAssertTrue(stale.wasCancelled)
    XCTAssertEqual(provider.calls.get().map(\.command), ["old-adapter", "new-adapter"])
    XCTAssertEqual(store.quota(for: .codex).state, .loaded)
  }

  func testRefreshPrefersGivenCustomCommandsOverFrontWorkspace() {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    store.customAdapterCommandProvider = { _ in "front-adapter" }

    finish(store.refresh(kinds: [.codex, .agy], customAdapterCommands: [.codex: "caller-adapter"]))
    XCTAssertEqual(
      provider.calls.get().map { "\($0.kind.rawValue):\($0.command ?? "nil")" }.sorted(),
      ["agy:front-adapter", "codex:caller-adapter"])

    let staleProvider = StubHarnessUsageProvider()
    let staleStore = makeStore(staleProvider)
    staleStore.customAdapterCommandProvider = { _ in "front-adapter" }
    finish(
      staleStore.refresh(kinds: [.codex], force: false, customAdapterCommands: [.codex: nil]))
    XCTAssertEqual(staleProvider.calls.get().map(\.command), [nil])
  }

  func testRefreshKeepsTheGivenCommandAfterTheLiveConnectionIsLost() throws {
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(kind: .codex, arguments: ["--cli-style", "codex"]),
        events: HarnessTestSupport.makeEvents())
    }
    HarnessTestSupport.closeConnection(conn)
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    store.customAdapterCommandProvider = { _ in "front-adapter" }
    store.liveQuotaConnection = { _ in conn }

    finish(store.refresh(kinds: [.codex], customAdapterCommands: [.codex: "caller-adapter"]))

    XCTAssertEqual(provider.calls.get().map(\.command), ["caller-adapter"])
    XCTAssertFalse(store.hasActiveProbes)
  }

  func testProbeMarksKindInUseAndTerminationCancelsIt() {
    let provider = StubHarnessUsageProvider()
    let gate = AsyncGate()
    provider.gates.set([gate])
    let store = makeStore(provider)

    store.refresh(kinds: [.agy])
    pumpMain(until: { gate.hasEntered })
    XCTAssertTrue(store.isKindInUse(.agy))
    XCTAssertTrue(store.hasActiveProbes)
    XCTAssertFalse(store.isKindInUse(.codex))

    HarnessEngineTestSupport.awaitMainVoid { await store.cancelAllAndWait() }
    XCTAssertTrue(gate.wasCancelled)
    XCTAssertFalse(store.hasActiveProbes)
    XCTAssertTrue(store.isTerminating)

    store.refresh(kinds: [.agy])
    store.handleSignal(.turnCompleted(kind: .agy, isRoot: true))
    XCTAssertEqual(provider.callCount, 1)

    store.forceImmediateShutdownForExit()
    XCTAssertEqual(provider.stopAllCount.get(), 1)
  }

  func testLiveSignalsApplyQuotaStatusAndClaudePatch() {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let meter = HarnessACPQuotaMeter(
      meterId: "five_hour", label: nil, usedPercent: 40, window: "PT5H", resetsAt: baseDate + 600,
      status: .ok)
    let status = HarnessACPQuotaStatus(pools: [
      HarnessACPQuotaPool(
        poolId: "plan", label: nil, description: nil, state: .available, meters: [meter])
    ])
    store.handleSignal(.quotaStatusUpdated(kind: .claude, status: status))
    XCTAssertEqual(store.quota(for: .claude).state, .loaded)
    XCTAssertEqual(store.quota(for: .claude).pools.first?.fiveHour?.usedPercent, 40)

    store.handleSignal(
      .claudeRateLimitReceived(
        HarnessACPClaudeRateLimit(
          rateLimitType: "seven_day", status: .warning, utilization: 0.9, resetsAt: baseDate + 900))
    )
    let pools = store.quota(for: .claude).pools
    XCTAssertEqual(pools.map(\.id), ["plan"])
    XCTAssertEqual(pools.first?.fiveHour?.usedPercent, 40, "既存の 5 時間枠を保持する")
    XCTAssertEqual(pools.first?.weekly?.usedPercent, 90)

    store.handleSignal(.quotaStatusUpdated(kind: .codex, status: HarnessACPQuotaStatus(pools: [])))
    XCTAssertEqual(store.quota(for: .codex).state, .unavailable)
    XCTAssertEqual(provider.callCount, 0)
  }

  func testTurnCompletedSignalsFollowPerCLIRules() {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini")], overage: nil)])
    let store = makeStore(provider)

    store.handleSignal(.turnCompleted(kind: .agy, isRoot: false))
    XCTAssertEqual(provider.callCount, 0, "子会話のターン完了では取得しない")

    store.handleSignal(.turnCompleted(kind: .agy, isRoot: true))
    pumpMain(until: { store.quota(for: .agy).state == .loaded && !store.isAnyRefreshing })
    XCTAssertEqual(provider.callCount, 1)

    uptime += 59
    store.handleSignal(.turnCompleted(kind: .agy, isRoot: true))
    XCTAssertEqual(provider.callCount, 1, "60 秒以内は再取得しない")

    store.handleSignal(.turnCompleted(kind: .codex, isRoot: true))
    store.handleSignal(.quotaCapableSessionConnected(kind: .codex))
    XCTAssertEqual(store.quota(for: .codex).state, .idle, "ライブ接続が無ければ未接続時取得へ切り替えない")
    XCTAssertEqual(provider.callCount, 1)
  }

  func testLiveOnlyKeepsCooldownAfterConfirmedEmptyQuota() throws {
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          kind: .codex, arguments: ["--cli-style", "codex", "--quota-json", #"{"pools":[]}"#]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    var connected: Set<HarnessAgentKind> = [.codex]
    store.liveQuotaConnection = { connected.contains($0) ? conn : nil }

    store.handleSignal(.quotaCapableSessionConnected(kind: .codex))
    XCTAssertTrue(store.quota(for: .codex).isRefreshing)
    pumpMain(until: { store.quota(for: .codex).state == .unavailable && !store.isAnyRefreshing })

    uptime += 14
    store.handleSignal(.turnCompleted(kind: .codex, isRoot: true))
    store.handleSignal(.turnCompleted(kind: .codex, isRoot: false))
    store.handleSignal(.quotaCapableSessionConnected(kind: .codex))
    XCTAssertFalse(store.quota(for: .codex).isRefreshing, "確定（枠なし）から間隔内は取り直さない")
    XCTAssertEqual(store.quota(for: .codex).state, .unavailable)

    uptime += 2
    store.handleSignal(.turnCompleted(kind: .codex, isRoot: true))
    XCTAssertTrue(store.quota(for: .codex).isRefreshing, "ターン完了の間隔（15 秒）の経過後は取り直す")
    pumpMain(until: { !store.isAnyRefreshing })
    XCTAssertEqual(store.quota(for: .codex).state, .unavailable)

    store.refresh(kinds: [.claude])
    XCTAssertEqual(store.quota(for: .claude).state, .unavailable)
    connected.insert(.claude)
    store.handleSignal(.quotaCapableSessionConnected(kind: .claude))
    XCTAssertTrue(store.quota(for: .claude).isRefreshing, "未接続時の同期確定は接続直後のライブ取得を止めない")
    pumpMain(until: { !store.isAnyRefreshing })
    XCTAssertEqual(provider.callCount, 0)
  }
}
