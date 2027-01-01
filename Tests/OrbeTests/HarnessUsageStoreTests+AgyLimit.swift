import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  private func notifyLimit(
    _ store: HarnessUsageStore, poolId: String = "gemini", resetsAt: Date? = nil
  ) {
    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: nil, sessionModelHints: nil,
        detail: exceeded(poolId: poolId, resetsAt: resetsAt), agyAdapterCommand: Self.agyAdapter))
  }

  func testAgyLimitSurvivesEarlierRefreshAndVerificationUntilTheNextQuery() throws {
    for warning in [false, true] {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let manual = AsyncGate()
      let check = AsyncGate()
      defer {
        manual.release()
        check.release()
      }
      provider.gates.set([manual, check])
      var notifications: [Bool] = []
      store.onPolicyChange = { _, manual in notifications.append(manual) }
      let available = pool("gemini", used: 0.1)
      provider.outcomes.set([.agy: .loaded(pools: [available], overage: nil)])
      let request = store.refresh(kinds: [.agy], isManual: true)
      pumpMain(until: { manual.hasEntered })
      let list = store.refresh(kinds: [.agy], workspaceId: UUID())
      let verification = warning ? verify(store) : nil
      if warning { pumpMain(until: { check.hasEntered }) }
      notifyLimit(store)
      manual.release()
      check.release()
      finish(list)
      finish(request)
      if let verification { XCTAssertEqual(try value(verification), .notExhausted) }
      XCTAssertEqual(notifications, [false, true])
      let confirmed = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
      XCTAssertTrue(confirmed.exhaustionSummary(forModel: "gemini", hints: .empty).isExhausted)
      finish(store.refresh(kinds: [.agy]))
      XCTAssertEqual(store.launchQuotas(agyCommand: nil)[.agy]?.pools, [available])
      XCTAssertEqual(notifications, [false, true, false])
    }
  }

  func testAgyLimitInheritsOnlyAFutureResetUnlessTheNotificationSpecifiesOne() throws {
    let reset = baseDate + 60
    for offset in [-1.0, 0.0, 1.0] {
      for specified in [false, true] {
        let provider = StubHarnessUsageProvider()
        let store = makeStore(provider)
        wallClock = baseDate
        provider.outcomes.set([
          .agy: .loaded(pools: [pool("gemini", resetsAt: reset)], overage: nil)
        ])
        finish(store.refresh(kinds: [.agy]))
        wallClock = reset + offset
        notifyLimit(store, resetsAt: specified ? reset + 600 : nil)
        let quota = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
        let summary = quota.exhaustionSummary(forModel: "gemini", hints: .empty, at: wallClock)
        XCTAssertTrue(summary.isExhausted)
        XCTAssertEqual(summary.recoveryAt, specified ? reset + 600 : (offset < 0 ? reset : nil))
      }
    }
  }

  func testAgyPartialLimitRejectsOnlyModelsOfTheReportedPool() throws {
    for poolId in ["gemini", "3p"] {
      let store = makeStore(StubHarnessUsageProvider())
      notifyLimit(store, poolId: poolId)
      let quota = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
      for (model, pool) in [("gemini-pro", "gemini"), ("claude-sonnet", "3p"), ("gpt-5", "3p")] {
        let evaluation = HarnessFallbackEvaluator.evaluate(
          kind: .agy, model: model, policy: HarnessFallbackFixtures.policy(quotas: [quota]))
        XCTAssertEqual(evaluation.isLaunchable, poolId != pool, "\(poolId) \(model)")
      }
    }
  }
}

extension HarnessUsageStoreTests {
  func testExpiredAgyPoolNeverUsesAnExhaustedPoolFromAnotherFamily() throws {
    for (active, expired, model) in [
      ("gemini", "3p", "claude-sonnet"), ("gemini", "3p", "gpt-5"),
      ("3p", "gemini", "gemini-pro"), ("claude", "gemini", "gemini-flash"),
    ] {
      for includesExpired in [true, false] {
        let provider = StubHarnessUsageProvider()
        let store = makeStore(provider)
        let reset = baseDate + 30
        wallClock = baseDate
        let pools =
          [pool(active)] + (includesExpired ? [pool(expired, used: 1, resetsAt: reset)] : [])
        provider.outcomes.set([.agy: .loaded(pools: pools, overage: nil)])
        finish(store.refresh(kinds: [.agy]))
        wallClock = reset
        notifyLimit(store, poolId: active)
        let quota = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
        let summary = quota.exhaustionSummary(forModel: model, hints: .empty, at: wallClock)
        XCTAssertTrue(summary.applicablePools.isEmpty, "\(active) / \(model)")
        let other = active == "gemini" ? "gemini-pro" : "gpt-5"
        XCTAssertTrue(
          quota.exhaustionSummary(forModel: other, hints: .empty, at: wallClock).isExhausted)
      }
    }
  }

  func testAgyRuntimeLimitUsesExplicitPoolOrAnIdentifiableModel() throws {
    for (model, family) in [
      ("gemini-pro", "gemini"), ("claude-sonnet", "3p"), ("gpt-5", "3p"), ("unknown", nil),
    ] {
      for (poolId, meter) in [("3p", "primary"), (nil, "primary"), (nil, nil)] {
        let store = makeStore(StubHarnessUsageProvider())
        store.handleSignal(
          .quotaExceeded(
            kind: .agy, model: model, sessionModelHints: nil,
            detail: exceeded(poolId: poolId, meterId: meter), agyAdapterCommand: Self.agyAdapter))
        let exhausted = store.launchQuotas(agyCommand: nil)[.agy]?.pools.filter(\.isExhausted) ?? []
        XCTAssertEqual(exhausted.map(\.id), [poolId ?? family].compactMap { $0 }, model)
      }
    }
  }

  func testInitialAgyQueryFillsOnlyPoolsWithoutANewerLimitAndStartsTTL() throws {
    let provider = StubHarnessUsageProvider()
    let store = makeStore(provider)
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    provider.outcomes.set([
      .agy: .loaded(pools: [pool("gemini", used: 0.1), pool("3p", used: 1)], overage: nil)
    ])
    let query = store.refreshIfStale(kinds: [.agy])
    pumpMain(until: { gate.hasEntered })
    notifyLimit(store)
    uptime += 60
    gate.release()
    finish(query)
    let quota = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
    for model in ["gemini-pro", "claude-sonnet"] {
      XCTAssertTrue(quota.exhaustionSummary(forModel: model, hints: .empty).isExhausted, model)
    }
    uptime += 299
    XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
    uptime += 1
    finish(try XCTUnwrap(store.refreshIfStale(kinds: [.agy])))
    XCTAssertEqual(provider.callCount, 2)
    let updated = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
    XCTAssertFalse(updated.exhaustionSummary(forModel: "gemini-pro", hints: .empty).isExhausted)
  }
}

extension HarnessUsageStoreTests {
  func testAgyQueryProtectsOnlyThePeriodUpdatedAfterItStarted() throws {
    for primary in [true, false] {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let gate = AsyncGate()
      defer { gate.release() }
      provider.gates.set([gate])
      let early = baseDate + 30
      let late = baseDate + 600
      func window(_ notified: Bool) -> HarnessQuotaWindow? {
        .init(usedFraction: notified ? 0.1 : 1, resetsAt: late, status: nil)
      }
      let answer = HarnessQuotaPool(
        id: "gemini", label: nil, fiveHour: window(primary), weekly: window(!primary))
      provider.outcomes.set([.agy: .loaded(pools: [answer], overage: nil)])
      let query = store.refresh(kinds: [.agy])
      pumpMain(until: { gate.hasEntered })
      store.handleSignal(
        .quotaExceeded(
          kind: .agy, model: "gemini-pro", sessionModelHints: nil,
          detail: exceeded(
            poolId: "gemini", meterId: primary ? "primary" : "secondary", resetsAt: early),
          agyAdapterCommand: Self.agyAdapter))
      gate.release()
      finish(query)
      let quota = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
      let summary = quota.exhaustionSummary(forModel: "gemini-pro", hints: .empty, at: early)
      XCTAssertEqual(summary.recoveryAt, late)
      XCTAssertEqual(quota.pools.first?.fiveHour?.resetsAt, primary ? early : late)
      XCTAssertEqual(quota.pools.first?.weekly?.resetsAt, primary ? late : early)
    }
  }

  func testAgyInferredPoolFollowsTheUniqueReportedFamilyInBothArrivalOrders() throws {
    for (model, id) in [("gemini-pro", "gemini models"), ("claude-sonnet", "claude")] {
      for notifyFirst in [true, false] {
        let provider = StubHarnessUsageProvider()
        let store = makeStore(provider)
        let gate = AsyncGate()
        defer { gate.release() }
        provider.gates.set([gate])
        provider.outcomes.set([.agy: .loaded(pools: [pool(id, used: 0.1)], overage: nil)])
        let request = store.refresh(kinds: [.agy])
        pumpMain(until: { gate.hasEntered })
        func notify() {
          store.handleSignal(
            .quotaExceeded(
              kind: .agy, model: model, sessionModelHints: nil,
              detail: exceeded(meterId: "primary"),
              agyAdapterCommand: Self.agyAdapter))
        }
        if notifyFirst { notify() }
        gate.release()
        finish(request)
        if !notifyFirst { notify() }
        let quota = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
        XCTAssertEqual(quota.pools.map(\.id), [id])
        XCTAssertTrue(quota.exhaustionSummary(forModel: model, hints: .empty).isExhausted)
      }
    }
  }

  func testEarlierWarningCannotOverwriteUnavailableOrChangeTheSuccessfulRefreshInterval() throws {
    for unavailable in [true, false] {
      let provider = StubHarnessUsageProvider()
      let store = makeStore(provider)
      let gate = AsyncGate()
      defer { gate.release() }
      provider.gates.set([gate])
      let earlier = verify(store)
      pumpMain(until: { gate.hasEntered })
      let limit = pool("gemini", used: 1)
      provider.outcomes.set([
        .agy: unavailable ? .unavailable : .loaded(pools: [limit], overage: nil)
      ])
      finish(store.refresh(kinds: [.agy], isManual: true))
      uptime += 100
      provider.outcomes.set([.agy: unavailable ? .loaded(pools: [limit], overage: nil) : .failed])
      gate.release()
      XCTAssertEqual(
        try value(earlier),
        unavailable ? HarnessFallbackFixtures.verifiedAgyExhaustion(limit) : .inconclusive)
      let quota = try XCTUnwrap(store.launchQuotas(agyCommand: nil)[.agy])
      XCTAssertEqual(quota.state, unavailable ? .unavailable : .loaded)
      XCTAssertEqual(quota.pools, unavailable ? [] : [limit])
      uptime += 31
      finish(store.refreshIfStale(kinds: [.agy]))
      XCTAssertEqual(provider.callCount, 2)
    }
  }
}
