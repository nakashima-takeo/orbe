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
