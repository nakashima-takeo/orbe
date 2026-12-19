import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ターン実行中の上限到達の即時反映と、`agy` の警告後の裏取り。
///
/// 壊れると何が起きるか: 上限に達していない枠まで上限到達として扱い、使える CLI・モデルを避ける。従量課金枠の
/// 使い切りで定額枠が消える。`agy` の裏取りが古い取得結果や失敗から上限到達を誤判定する。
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

  /// `claude` のモデル専用枠の上限到達は、未取得の枠でもその週間枠だけに反映し、基本枠を変えない。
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
        kind: .claude, model: "claude-opus-4-7",
        detail: exceeded(poolId: "seven_day_opus", resetsAt: baseDate + 3_600)))

    let quota = store.quota(for: .claude)
    XCTAssertEqual(quota.pools.first { $0.id == "plan" }, plan, "基本枠は変えない")
    let opus = try XCTUnwrap(quota.pools.first { $0.id == "seven_day_opus" })
    XCTAssertNil(opus.fiveHour, "モデル専用枠に 5 時間枠を作らない")
    XCTAssertEqual(opus.weekly?.status, .exceeded)
    XCTAssertEqual(opus.weekly?.resetsAt, baseDate + 3_600)
    XCTAssertTrue(quota.exhaustionSummary(forModel: "claude-opus-4-7").isExhausted)
    XCTAssertFalse(quota.exhaustionSummary(forModel: "claude-sonnet-4-5").isExhausted)
  }

  /// `claude` の `rateLimit` が示すモデル専用枠の上限到達は、枠 ID が無くてもその週間枠だけに反映する。使用割合が
  /// 無ければ使い切りとし、リセット時刻は `rateLimit` に無ければエラー本体の値で補う。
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
        kind: .claude, model: "claude-opus-4-7",
        detail: exceeded(resetsAt: baseDate + 7_200, rateLimit: rateLimit)))

    let quota = store.quota(for: .claude)
    XCTAssertEqual(quota.pools.first { $0.id == "plan" }, plan, "基本枠は変えない")
    let opus = try XCTUnwrap(quota.pools.first { $0.id == "seven_day_opus" })
    XCTAssertEqual(opus.weekly?.status, .exceeded)
    XCTAssertEqual(opus.weekly?.usedPercent, 100)
    XCTAssertEqual(opus.weekly?.resetsAt, baseDate + 7_200)
    XCTAssertFalse(quota.exhaustionSummary(forModel: "claude-sonnet-4-5").isExhausted)
  }

  /// 適用先の枠を特定できない上限到達は利用枠を書き換えず、間隔判定に掛けずライブ接続から取り直す。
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

    store.handleSignal(.quotaExceeded(kind: .codex, model: "gpt-5.2", detail: exceeded()))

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
      .quotaExceeded(kind: .claude, model: "claude-opus-4-7", detail: exceeded(rateLimit: untyped)))
    XCTAssertEqual(store.quota(for: .claude).state, .unavailable, "未接続の claude は取り直さず書き換えない")
    XCTAssertTrue(store.quota(for: .claude).pools.isEmpty)
  }

  /// `codex` の上限到達は、`meterId` の示す枠（`secondary` は週間枠）を、実行中モデルの枠グループにだけ反映する。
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
        kind: .codex, model: "gpt-5.2[high]", detail: exceeded(meterId: "secondary")))

    let pools = store.quota(for: .codex).pools
    XCTAssertEqual(pools.first { $0.id == "codex" }, before.first { $0.id == "codex" })
    let model = try XCTUnwrap(pools.first { $0.id == "gpt-5.2" })
    XCTAssertEqual(model.weekly?.status, .exceeded)
    XCTAssertEqual(model.fiveHour?.usedPercent, 10, "5 時間枠は変えない")
  }

  /// 従量課金枠の上限到達は従量課金枠だけを使い切りにし、定額枠を変えない。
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
      .quotaExceeded(kind: .claude, model: "claude-opus-4-7", detail: exceeded(rateLimit: overage)))
    store.handleSignal(
      .quotaExceeded(kind: .codex, model: "gpt-5.2", detail: exceeded(poolId: "credits")))

    XCTAssertEqual(store.quota(for: .claude).pools, claudePools)
    XCTAssertEqual(store.quota(for: .claude).overage?.poolId, "extra_usage")
    XCTAssertEqual(store.quota(for: .claude).overage?.availability, .exhausted)
    XCTAssertEqual(store.quota(for: .codex).pools, codexPools)
    XCTAssertEqual(store.quota(for: .codex).overage?.availability, .exhausted)
    XCTAssertEqual(store.quota(for: .codex).overage?.isUnlimited, false)
  }

  /// 従量課金枠の実行時拒否は、拒否を受けたモデルに効くプールへ範囲を絞った証跡を残し、拒否より前に始めた
  /// 取得を取り消す（拒否前の古い利用枠で証跡を上書きしない）。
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
      .quotaExceeded(kind: .codex, model: "gpt-5.2", detail: exceeded(poolId: "credits")))

    XCTAssertTrue(stale.wasCancelled, "拒否より前に始めた取得は取り消す")
    let quota = store.quota(for: .codex)
    XCTAssertEqual(quota.overage?.runtimeRejection?.scopedPoolIds, ["codex"])
    XCTAssertTrue(quota.isRuntimeOverageRejectionActive(forModel: "gpt-5.2", at: wallClock))
    XCTAssertFalse(
      quota.isRuntimeOverageRejectionActive(
        forModel: "gpt-5.2",
        at: try XCTUnwrap(quota.overage?.runtimeRejection?.expiresAt)),
      "失効時刻を過ぎた証跡は効かない")
  }

  /// 従量課金枠の実行時拒否の証跡は、拒否後の部分通知（`claude` の `rateLimit`）では消えず、拒否を反映しない
  /// 取得結果の着地か、未接続の `claude` で定額枠が失効したときだけ消える。
  func testClaudeOverageRejectionSurvivesPartialRateLimitUntilSettled() throws {
    let store = makeStore(StubHarnessUsageProvider())
    store.handleSignal(
      .claudeRateLimitReceived(
        HarnessACPClaudeRateLimit(
          rateLimitType: "five_hour", status: .ok, utilization: 0.25, resetsAt: baseDate + 60)))
    let overage = HarnessACPClaudeRateLimit(
      rateLimitType: "overage", status: .exceeded, utilization: 1, resetsAt: nil)
    store.handleSignal(
      .quotaExceeded(kind: .claude, model: "claude-opus-4-7", detail: exceeded(rateLimit: overage)))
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

  /// 実行時拒否の直後はライブ接続から取り直し、取り直した利用枠の着地で証跡を消す。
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
      .quotaExceeded(kind: .codex, model: "gpt-5.2", detail: exceeded(poolId: "credits")))
    XCTAssertNotNil(store.quota(for: .codex).overage?.runtimeRejection)

    pumpMain(until: { !store.isAnyRefreshing })
    XCTAssertGreaterThan(liveFetches, fetchesBeforeRejection, "間隔判定に掛けず取り直す")
    XCTAssertNil(store.quota(for: .codex).overage?.runtimeRejection, "取り直した利用枠の着地で消す")
  }

  /// 裏取りは進行中の取得に合流せず取り直し、取り直した利用枠でモデルに効く枠の上限到達を判定する。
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

  /// 裏取りの進行中に別の裏取りが始まると、先行側は後続の取り直しの結果へ乗り換えて判定する。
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

  /// 取り直しに失敗したとき、取り直し中に構成が変わったときは、手元の利用枠が上限でも判定できないとする。
  func testAgyVerificationIsInconclusiveWithoutFreshQuota() throws {
    let provider = StubHarnessUsageProvider()
    provider.outcomes.set([.agy: .loaded(pools: [pool("gemini", used: 1)], overage: nil)])
    let store = makeStore(provider)
    finish(store.refresh(kinds: [.agy]))
    XCTAssertTrue(store.quota(for: .agy).exhaustionSummary(forModel: nil).isExhausted)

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

  /// 裏取りを待つ側が取り消されたら、取り直しの完了を待たずに判定できないとして戻る。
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
