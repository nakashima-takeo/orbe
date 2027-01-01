import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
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

  func testAgyNotQueriedAndUnavailableRespectAutoRefreshTTL() throws {
    let customAdapter = HarnessAdapterCommand(
      executable: "/bin/sh", arguments: ["-c", "--", "agy --mode acp \"$@\"", "_"],
      customAdapterCommand: "agy --mode acp",
      agyLaunch: .init(executable: nil, probePrefix: nil))
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([.agy: .notQueried])
    provider.agyAdapters.set(["agy --mode acp": customAdapter])
    let store = makeStore(provider)
    store.customAdapterCommandProvider = { _ in "agy --mode acp" }
    let status = HarnessACPQuotaStatus(pools: [
      HarnessACPQuotaPool(
        poolId: "gemini", label: nil, description: nil, state: .exhausted,
        meters: [
          HarnessACPQuotaMeter(
            meterId: "primary", label: nil, usedPercent: 100, window: "PT5H",
            resetsAt: baseDate + 60, status: .exceeded)
        ])
    ])
    store.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: customAdapter))
    wallClock = baseDate + 61

    finish(store.refreshIfStale(kinds: [.agy]))
    XCTAssertEqual(provider.callCount, 1)
    uptime += 299
    XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
    XCTAssertEqual(provider.callCount, 1)

    uptime += 2
    finish(store.refreshIfStale(kinds: [.agy]))
    XCTAssertEqual(provider.callCount, 2)

    let missingProvider = StubHarnessUsageProvider()
    missingProvider.outcomes.set([.agy: .unavailable])
    let missingStore = HarnessUsageStore(provider: missingProvider)
    missingStore.monotonicNow = { [unowned self] in uptime }
    missingStore.now = { [unowned self] in wallClock }
    missingStore.agyAdapterCommandProvider = { _ in nil }
    finish(missingStore.refreshIfStale(kinds: [.agy]))
    XCTAssertEqual(missingStore.quota(for: .agy).state, .unavailable)
    XCTAssertEqual(missingProvider.callCount, 1)
    uptime += 299
    XCTAssertNil(missingStore.refreshIfStale(kinds: [.agy]))
    XCTAssertEqual(missingProvider.callCount, 1)
  }
}
