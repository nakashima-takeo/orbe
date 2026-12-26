import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  private func status(_ text: String) throws -> HarnessACPQuotaStatus {
    let value = try XCTUnwrap(HarnessJSONValue.parse(line: Data(text.utf8)))
    return try XCTUnwrap(HarnessACPDecode.quotaStatus(value))
  }

  private func exceeded(
    poolId: String? = nil,
    meterId: String? = nil,
    resetsAt: Date? = nil,
    rateLimit: HarnessACPClaudeRateLimit? = nil
  ) -> HarnessTurnQuotaExceeded {
    HarnessTurnQuotaExceeded(
      poolId: poolId, meterId: meterId, resetsAt: resetsAt, rateLimit: rateLimit,
      source: .acpError)
  }

  private func verify(_ store: HarnessUsageStore, model: String?) -> Task<
    HarnessAgyExhaustionVerification, Never
  > {
    Task { @MainActor in await store.verifyAgyQuotaExhaustion(forModel: model) }
  }

  private func value(
    _ task: Task<HarnessAgyExhaustionVerification, Never>
  ) throws -> HarnessAgyExhaustionVerification {
    try HarnessEngineTestSupport.awaitMain { await task.value }
  }

  func testRuntimeQuotaExceededMarksOnlyNamedClaudeModelPool() throws {
    let store = makeStore(StubHarnessUsageProvider())
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .claude,
        status: try status(
          #"{"pools":[{"poolId":"plan","state":"available","meters":["#
            + #"{"meterId":"five_hour","usedPercent":40,"window":"PT5H"}]}]}"#)))
    let plan = store.quota(for: .claude).pools.first

    store.handleSignal(
      .quotaExceeded(
        kind: .claude, model: "claude-opus-4-7", sessionModelHints: nil,
        detail: exceeded(poolId: "seven_day_opus", resetsAt: baseDate + 3_600)))

    let quota = store.quota(for: .claude)
    XCTAssertEqual(quota.pools.first { $0.id == "plan" }, plan, "基本枠は変えない")
    let opus = try XCTUnwrap(quota.pools.first { $0.id == "seven_day_opus" })
    XCTAssertNil(opus.fiveHour, "モデル専用枠に 5 時間枠を作らない")
    XCTAssertEqual(opus.weekly?.status, .exceeded)
    XCTAssertEqual(opus.weekly?.resetsAt, baseDate + 3_600)
    XCTAssertTrue(quota.exhaustionSummary(forModel: "claude-opus-4-7", hints: .empty).isExhausted)
    XCTAssertFalse(
      quota.exhaustionSummary(forModel: "claude-sonnet-4-5", hints: .empty).isExhausted)
  }

  func testRuntimeQuotaExceededFollowsClaudeRateLimitType() throws {
    let store = makeStore(StubHarnessUsageProvider())
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .claude,
        status: try status(
          #"{"pools":[{"poolId":"plan","state":"available","meters":["#
            + #"{"meterId":"five_hour","usedPercent":40,"window":"PT5H"}]}]}"#)))
    let plan = store.quota(for: .claude).pools.first

    let rateLimit = HarnessACPClaudeRateLimit(
      rateLimitType: "seven_day_opus", status: .exceeded, utilization: nil, resetsAt: nil)
    store.handleSignal(
      .quotaExceeded(
        kind: .claude, model: "claude-opus-4-7", sessionModelHints: nil,
        detail: exceeded(resetsAt: baseDate + 7_200, rateLimit: rateLimit)))

    let quota = store.quota(for: .claude)
    XCTAssertEqual(quota.pools.first { $0.id == "plan" }, plan, "基本枠は変えない")
    let opus = try XCTUnwrap(quota.pools.first { $0.id == "seven_day_opus" })
    XCTAssertEqual(opus.weekly?.status, .exceeded)
    XCTAssertEqual(opus.weekly?.usedPercent, 100)
    XCTAssertEqual(opus.weekly?.resetsAt, baseDate + 7_200)
    XCTAssertFalse(
      quota.exhaustionSummary(forModel: "claude-sonnet-4-5", hints: .empty).isExhausted)
  }

  func testUnidentifiedRuntimeQuotaExceededRefetchesWithoutPatching() throws {
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          kind: .codex, arguments: ["--cli-style", "codex", "--quota-json", #"{"pools":[]}"#]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }
    let store = makeStore(StubHarnessUsageProvider())
    store.liveQuotaConnection = { $0 == .codex ? conn : nil }
    store.handleSignal(.quotaCapableSessionConnected(kind: .codex))
    pumpMain(until: { store.quota(for: .codex).state == .unavailable && !store.isAnyRefreshing })

    store.handleSignal(
      .quotaExceeded(kind: .codex, model: "gpt-5.2", sessionModelHints: nil, detail: exceeded()))

    XCTAssertNotEqual(store.quota(for: .codex).state, .loaded, "存在しない枠を作らない")
    XCTAssertTrue(store.quota(for: .codex).pools.isEmpty)
    XCTAssertTrue(store.quota(for: .codex).isRefreshing, "直前の取得からの間隔内でも取り直す")
    pumpMain(until: { !store.isAnyRefreshing })
    XCTAssertEqual(store.quota(for: .codex).state, .unavailable)
    XCTAssertTrue(store.quota(for: .codex).pools.isEmpty)

    store.refresh(kinds: [.claude])
    let untyped = HarnessACPClaudeRateLimit(
      rateLimitType: nil, status: .exceeded, utilization: 1, resetsAt: nil)
    store.handleSignal(
      .quotaExceeded(
        kind: .claude, model: "claude-opus-4-7", sessionModelHints: nil,
        detail: exceeded(rateLimit: untyped)))
    XCTAssertEqual(store.quota(for: .claude).state, .unavailable, "未接続の claude は取り直さず書き換えない")
    XCTAssertTrue(store.quota(for: .claude).pools.isEmpty)
  }

  func testRuntimeQuotaExceededSelectsCodexWindowOfRunningModel() throws {
    let store = makeStore(StubHarnessUsageProvider())
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .codex,
        status: try status(
          #"{"pools":[{"poolId":"codex","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":30,"window":"PT5H"}]},"#
            + #"{"poolId":"gpt-5.2","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"},"#
            + #"{"meterId":"secondary","usedPercent":10,"window":"P7D"}]}]}"#)))
    let before = store.quota(for: .codex).pools

    store.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "gpt-5.2[high]", sessionModelHints: nil,
        detail: exceeded(meterId: "secondary")))

    let pools = store.quota(for: .codex).pools
    XCTAssertEqual(pools.first { $0.id == "codex" }, before.first { $0.id == "codex" })
    let model = try XCTUnwrap(pools.first { $0.id == "gpt-5.2" })
    XCTAssertEqual(model.weekly?.status, .exceeded)
    XCTAssertEqual(model.fiveHour?.usedPercent, 10, "5 時間枠は変えない")
  }

  func testRuntimeOverageExceededLeavesFixedPoolsIntact() throws {
    let store = makeStore(StubHarnessUsageProvider())
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .claude,
        status: try status(
          #"{"pools":[{"poolId":"plan","state":"available","meters":["#
            + #"{"meterId":"five_hour","usedPercent":40,"window":"PT5H"}]}]}"#)))
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .codex,
        status: try status(
          #"{"pools":[{"poolId":"codex","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":30,"window":"PT5H"}]},"#
            + #"{"poolId":"credits","state":"available","meters":[]}]}"#)))
    let claudePools = store.quota(for: .claude).pools
    let codexPools = store.quota(for: .codex).pools

    let overage = HarnessACPClaudeRateLimit(
      rateLimitType: "overage", status: .exceeded, utilization: 1, resetsAt: nil)
    store.handleSignal(
      .quotaExceeded(
        kind: .claude, model: "claude-opus-4-7", sessionModelHints: nil,
        detail: exceeded(rateLimit: overage)))
    store.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "gpt-5.2", sessionModelHints: nil,
        detail: exceeded(poolId: "credits")))

    XCTAssertEqual(store.quota(for: .claude).pools, claudePools)
    XCTAssertEqual(store.quota(for: .claude).overage?.poolId, "extra_usage")
    XCTAssertEqual(store.quota(for: .claude).overage?.availability, .exhausted)
    XCTAssertEqual(store.quota(for: .codex).pools, codexPools)
    XCTAssertEqual(store.quota(for: .codex).overage?.availability, .exhausted)
    XCTAssertEqual(store.quota(for: .codex).overage?.isUnlimited, false)
  }

  func testRuntimeOverageRejectionScopesPoolsAndCancelsInFlightRefresh() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    store.handleSignal(
      .quotaStatusUpdated(
        kind: .codex,
        status: try status(
          #"{"pools":[{"poolId":"codex","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
            + #"{"poolId":"credits","state":"available","meters":[]}]}"#)))
    let stale = AsyncGate()
    provider.gates.set([stale])
    store.refresh(kinds: [.codex])
    pumpMain(until: { stale.hasEntered })

    store.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "gpt-5.2", sessionModelHints: nil,
        detail: exceeded(poolId: "credits")))

    XCTAssertTrue(stale.wasCancelled, "拒否より前に始めた取得は取り消す")
    let quota = store.quota(for: .codex)
    XCTAssertEqual(quota.overage?.runtimeRejection?.scopedPoolIds, ["codex"])
    XCTAssertTrue(
      quota.isRuntimeOverageRejectionActive(forModel: "gpt-5.2", hints: .empty, at: wallClock))
    XCTAssertFalse(
      quota.isRuntimeOverageRejectionActive(
        forModel: "gpt-5.2",
        hints: .empty,
        at: try XCTUnwrap(quota.overage?.runtimeRejection?.expiresAt)),
      "失効時刻を過ぎた証跡は効かない")
  }

  func testClaudeOverageRejectionSurvivesPartialRateLimitUntilSettled() throws {
    let store = makeStore(StubHarnessUsageProvider())
    store.handleSignal(
      .claudeRateLimitReceived(
        HarnessACPClaudeRateLimit(
          rateLimitType: "five_hour", status: .ok, utilization: 0.25, resetsAt: baseDate + 60)))
    let overage = HarnessACPClaudeRateLimit(
      rateLimitType: "overage", status: .exceeded, utilization: 1, resetsAt: nil)
    store.handleSignal(
      .quotaExceeded(
        kind: .claude, model: "claude-opus-4-7", sessionModelHints: nil,
        detail: exceeded(rateLimit: overage)))
    let rejection = try XCTUnwrap(store.quota(for: .claude).overage?.runtimeRejection)

    store.handleSignal(
      .claudeRateLimitReceived(
        HarnessACPClaudeRateLimit(
          rateLimitType: "overage", status: .ok, utilization: 0.5, resetsAt: nil)))
    XCTAssertEqual(store.quota(for: .claude).overage?.runtimeRejection, rejection, "部分通知では消さない")

    wallClock = baseDate + 61
    store.refresh(kinds: [.claude])
    XCTAssertEqual(store.quota(for: .claude).state, .unavailable)
    XCTAssertNil(store.quota(for: .claude).overage?.runtimeRejection, "定額枠の失効で消す")
  }

  func testRuntimeOverageRejectionClearsOnForcedLiveRefetch() throws {
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          kind: .codex,
          arguments: [
            "--cli-style", "codex", "--quota-json",
            #"{"pools":[{"poolId":"codex","state":"available","meters":["#
              + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
              + #"{"poolId":"credits","state":"available","meters":[]}]}"#,
          ]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }
    let store = makeStore(StubHarnessUsageProvider())
    var liveFetches = 0
    store.liveQuotaConnection = { kind in
      guard kind == .codex else { return nil }
      liveFetches += 1
      return conn
    }
    store.handleSignal(.quotaCapableSessionConnected(kind: .codex))
    pumpMain(until: { store.quota(for: .codex).state == .loaded && !store.isAnyRefreshing })
    let fetchesBeforeRejection = liveFetches

    store.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "gpt-5.2", sessionModelHints: nil,
        detail: exceeded(poolId: "credits")))
    XCTAssertNotNil(store.quota(for: .codex).overage?.runtimeRejection)

    pumpMain(until: { !store.isAnyRefreshing })
    XCTAssertGreaterThan(liveFetches, fetchesBeforeRejection, "間隔判定に掛けず取り直す")
    XCTAssertNil(store.quota(for: .codex).overage?.runtimeRejection, "取り直した利用枠の着地で消す")
  }

  func testAgyVerificationRefetchesInsteadOfJoiningInFlightRefresh() throws {
    let provider = StubHarnessUsageProvider()
    let stale = AsyncGate()
    provider.gates.set([stale])
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 0.5)], overage: nil)])
    let store = makeStore(provider)
    store.refresh(kinds: [.agy])
    pumpMain(until: { stale.hasEntered })

    provider.outcomes.set([
      .agy: .loaded(pools: [pool("gemini", used: 1, resetsAt: baseDate + 3_600)], overage: nil)
    ])
    let result = try value(verify(store, model: "gemini-3-pro"))

    XCTAssertEqual(result, .exhausted(poolId: "gemini", resetsAt: baseDate + 3_600))
    XCTAssertTrue(stale.wasCancelled, "進行中の取得は取り消す")
    XCTAssertEqual(provider.callCount, 2)
  }

  func testEarlierAgyVerificationAdoptsLaterRefetch() throws {
    let provider = StubHarnessUsageProvider()
    let first = AsyncGate()
    let second = AsyncGate()
    provider.gates.set([first, second])
    provider.outcomes.set([
      .agy: .loaded(pools: [pool("gemini", used: 1, resetsAt: baseDate + 3_600)], overage: nil)
    ])
    let store = makeStore(provider)
    let earlier = verify(store, model: "gemini-3-pro")
    pumpMain(until: { first.hasEntered })

    let later = verify(store, model: "gemini-3-pro")
    pumpMain(until: { second.hasEntered })
    XCTAssertTrue(first.wasCancelled, "先行の取り直しは取り消す")
    second.release()

    let expected = HarnessAgyExhaustionVerification.exhausted(
      poolId: "gemini", resetsAt: baseDate + 3_600)
    XCTAssertEqual(try value(earlier), expected)
    XCTAssertEqual(try value(later), expected)
    XCTAssertEqual(provider.callCount, 2)
  }

  func testAgyVerificationIsInconclusiveWithoutFreshQuota() throws {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 1)], overage: nil)])
    let store = makeStore(provider)
    finish(store.refresh(kinds: [.agy]))
    XCTAssertTrue(
      store.quota(for: .agy).exhaustionSummary(forModel: nil, hints: .empty).isExhausted)

    provider.outcomes.set([.agy: .failed])
    XCTAssertEqual(try value(verify(store, model: nil)), .inconclusive, "取り直しの失敗")

    let gate = AsyncGate()
    provider.gates.set([gate])
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 1)], overage: nil)])
    let changed = verify(store, model: nil)
    pumpMain(until: { gate.hasEntered })
    store.invalidateAdapterConfiguration(for: .agy)
    gate.release()
    XCTAssertEqual(try value(changed), .inconclusive, "取り直し中の構成変更")
  }

  func testCancelledAgyVerificationReturnsWithoutWaitingForRefetch() throws {
    let provider = StubHarnessUsageProvider()
    let gate = AsyncGate()
    provider.gates.set([gate])
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 1)], overage: nil)])
    let store = makeStore(provider)
    let waiter = verify(store, model: nil)
    pumpMain(until: { gate.hasEntered })

    waiter.cancel()

    XCTAssertEqual(try value(waiter), .inconclusive)
    gate.release()
  }
}
