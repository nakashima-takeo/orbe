import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 未接続時取得の結果を順に返し、指定回の取得をゲートで止める差し替えプロバイダ。
final class StubHarnessUsageProvider: HarnessUsageProvider, @unchecked Sendable {
  let outcomes = LockedBox<[HarnessAgentKind: HarnessUsageFetchOutcome]>([:])
  let calls = LockedBox<[(kind: HarnessAgentKind, command: String?)]>([])
  let gates = LockedBox<[AsyncGate]>([])
  let stopAllCount = LockedBox(0)

  var callCount: Int { calls.get().count }

  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessUsageFetchOutcome {
    calls.mutate { $0.append((kind, customAdapterCommand)) }
    let gate = gates.mutate { $0.isEmpty ? nil : $0.removeFirst() }
    if let gate, await !gate.wait() { return .failed }
    return outcomes.get()[kind] ?? .unavailable
  }

  func signalImmediateStopAll() {
    stopAllCount.mutate { $0 += 1 }
  }
}

/// プラン使用量ストアの同期前処理・更新間隔・重複抑止・取消・終了回収・通知適用を守る。
///
/// 壊れると何が起きるか: タブを開くたびに CLI を起動し続ける。未接続の `claude` や回収中のアダプタで
/// 読み込み表示が出たまま消えない。設定変更前の古い結果が後から書き戻される。終了時に取得プロセスが残る。
@MainActor
final class HarnessUsageStoreTests: OrbeTestCase {
  var uptime: TimeInterval = 1_000
  let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
  var wallClock = Date(timeIntervalSince1970: 1_800_000_000)

  func makeStore(_ provider: StubHarnessUsageProvider) -> HarnessUsageStore {
    let store = HarnessUsageStore(provider: provider)
    store.monotonicNow = { [unowned self] in uptime }
    store.now = { [unowned self] in wallClock }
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

  /// 手動更新は取得し、確定結果は TTL 内の自動更新で再取得しない。TTL 経過で再取得する。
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

  /// 失効した枠を含む `.loaded` は TTL 内でも自動更新で再取得する。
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

  /// 確定した `.unavailable` は TTL の間キャッシュし、一時失敗は 30 秒後に再試行する。失敗しても既存の使用量は残す。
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

  /// 取得中の再要求は同じ取得に合流し、プロセスを重ねて起動しない。取得中は `.loading` と `isRefreshing` を示す。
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

  /// 未接続の `claude` は非同期取得を起こさず同期で確定し、`.loading` を経由しない。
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

  /// アダプタの導入・削除中は取得を起こさず、`.loading` にも遷移しない。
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

  /// 構成変更の無効化は進行中の取得を取り消して結果を捨て、新しい構成で取得し直す。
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

  /// 呼び出し元が CLI ごとのカスタムコマンドを指定した取得はそのコマンド（未設定の指定を含む）を使い、
  /// 指定のない CLI は前面 workspace のカスタムコマンドを使う。
  func testRefreshPrefersGivenCustomCommandsOverFrontWorkspace() {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    store.customAdapterCommandProvider = { _ in "front-adapter" }

    finish(store.refresh(kinds: [.codex, .agy], customAdapterCommands: [.codex: "caller-adapter"]))
    // CLI ごとの取得は並行に起動するため、起動の順は決まらない。
    XCTAssertEqual(
      provider.calls.get().map { "\($0.kind.rawValue):\($0.command ?? "nil")" }.sorted(),
      ["agy:front-adapter", "codex:caller-adapter"])

    let staleProvider = StubHarnessUsageProvider()
    let staleStore = makeStore(staleProvider)
    staleStore.customAdapterCommandProvider = { _ in "front-adapter" }
    finish(staleStore.refreshIfStale(kinds: [.codex], customAdapterCommands: [.codex: nil]))
    XCTAssertEqual(staleProvider.calls.get().map(\.command), [nil])
  }

  /// 取得中は `isKindInUse` が真になり、終了時は全取得を取り消して回収を待てる。終了後は取得も通知も受け付けない。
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

  /// `quota/status` 通知と `_claude/rateLimit` を即時に反映し、両者は同じ基本枠へ合流する。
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

  /// ターン完了は、`agy` ではルート会話のときだけ間隔を空けて未接続時取得を起こし、
  /// `claude`・`codex` ではライブ接続が無ければ何もしない。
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

  /// ライブ接続の取得は、確定（枠なし）の後もターン完了・接続のたびには取り直さず（取得中へ戻して点滅させない）、
  /// 間隔の経過後だけ取り直す。未接続の `claude` の同期確定は取得として数えず、直後の接続でライブ取得する。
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
