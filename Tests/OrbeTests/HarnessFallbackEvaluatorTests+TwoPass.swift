import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessFallbackEvaluatorTests {
  private typealias Fixture = HarnessFallbackFixtures

  func testOverageIsUsedOnlyAfterEveryCandidatePlanIsUnavailable() {
    let chain = [
      Fixture.candidate(.claude, "claude-opus-4-6"), Fixture.candidate(.codex, "gpt-5.4"),
    ]
    let claudeOverage = Fixture.overage(.claude, availability: .available)
    func quotas(claude: Int, codex: Int) -> [HarnessCLIQuota] {
      [
        Fixture.quota(
          .claude, pools: [Fixture.pool("plan", fiveHour: claude)], overage: claudeOverage),
        Fixture.quota(.codex, pools: [Fixture.pool("codex", fiveHour: codex)]),
      ]
    }
    struct Expected {
      let selected: HarnessAgentKind
      let usingOverage: Bool
      let rootDidFallback: Bool
    }
    func check(
      _ threshold: HarnessFallbackThreshold, used: (claude: Int, codex: Int), expect: Expected,
      line: UInt = #line
    ) {
      let selected = expect.selected
      let usingOverage = expect.usingOverage
      let rootDidFallback = expect.rootDidFallback
      let policy = Fixture.policy(
        threshold: threshold, overage: .afterPlan,
        quotas: quotas(claude: used.claude, codex: used.codex))
      let resolution = HarnessFallbackEvaluator.resolve(chain: chain, policy: policy)
      XCTAssertEqual(resolution.selected?.kind, selected, line: line)
      XCTAssertEqual(
        resolution.selectedIndex.map { resolution.evaluations[$0].usingOverage }, usingOverage,
        line: line)
      let model = chain.first { $0.kind == selected }?.model
      XCTAssertEqual(
        HarnessFallbackResolver.resolveRootLaunch(
          kind: .claude, model: "claude-opus-4-6", chain: chain, policy: policy),
        .launch(
          kind: selected, model: model, initialModelMode: .required, didFallback: rootDidFallback),
        line: line)
    }

    check(
      .percent90, used: (92, 12),
      expect: Expected(selected: .codex, usingOverage: false, rootDidFallback: true))
    check(
      .limitOnly, used: (100, 12),
      expect: Expected(selected: .codex, usingOverage: false, rootDidFallback: true))
    check(
      .percent90, used: (92, 95),
      expect: Expected(selected: .claude, usingOverage: false, rootDidFallback: false))
    check(
      .limitOnly, used: (100, 100),
      expect: Expected(selected: .claude, usingOverage: true, rootDidFallback: false))

    XCTAssertEqual(
      HarnessFallbackResolver.resolveRootLaunch(
        kind: .codex, model: "gpt-5.4", chain: chain,
        policy: Fixture.policy(overage: .afterPlan, quotas: quotas(claude: 100, codex: 100))),
      .launch(
        kind: .claude, model: "claude-opus-4-6", initialModelMode: .required, didFallback: true),
      "選択中が従量課金枠で継続できなければ、継続できる候補へ退避する")
  }

  func testRecoveryFollowsLatestReachedWindowAndIsUnknownWhenAnyIsUnknown() {
    func evaluate(fiveHour: HarnessQuotaWindow?, weekly: HarnessQuotaWindow?)
      -> HarnessCandidateEvaluation
    {
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: nil,
        policy: Fixture.policy(
          quotas: [
            Fixture.quota(
              .claude,
              pools: [HarnessQuotaPool(id: "plan", label: nil, fiveHour: fiveHour, weekly: weekly)])
          ]))
    }

    let known = evaluate(
      fiveHour: Fixture.window(100, resetsIn: 1_200),
      weekly: Fixture.window(100, resetsIn: 259_200))
    guard case .quotaReached(_, true, .weekly, let recoveryAt, _) = known.unavailability else {
      return XCTFail("両窓の上限到達は解除が遅い週間枠で決まる: \(known)")
    }
    XCTAssertEqual(recoveryAt, Fixture.now.addingTimeInterval(259_200))

    let unknown = evaluate(
      fiveHour: Fixture.window(100, resetsIn: 1_200), weekly: Fixture.window(100, resetsIn: nil))
    guard case .quotaReached(_, true, .weekly, nil, _) = unknown.unavailability else {
      return XCTFail("解除時刻不明の到達窓があれば回復時刻は不明: \(unknown)")
    }
    XCTAssertNil(
      HarnessFallbackEvaluator.resolve(
        chain: [Fixture.candidate(.claude, "claude-opus-4-6")],
        policy: Fixture.policy(
          quotas: [
            Fixture.quota(
              .claude,
              pools: [
                HarnessQuotaPool(
                  id: "plan", label: nil, fiveHour: Fixture.window(100, resetsIn: 1_200),
                  weekly: Fixture.window(100, resetsIn: nil))
              ])
          ])
      ).earliestRecoveryAt, "5 時間枠の解除で回復したと誤認しない")
  }

  func testCodexDedicatedPoolExcludesBasePoolReservation() {
    let reserved: Set<HarnessQuotaPoolKey> = [HarnessQuotaPoolKey(kind: .codex, poolId: "codex")]
    let fetched = HarnessFallbackEvaluator.evaluate(
      kind: .codex, model: "gpt-5.4",
      policy: Fixture.policy(
        reserved: reserved,
        quotas: [
          Fixture.quota(
            .codex,
            pools: [Fixture.pool("codex", fiveHour: 10), Fixture.pool("gpt-5.4", fiveHour: 10)])
        ]))
    XCTAssertEqual(fetched.applicablePools.map(\.id), ["gpt-5.4"])
    XCTAssertFalse(fetched.isReserved, "専用プールで動くモデルは基本プールの温存の対象外")
    XCTAssertTrue(fetched.isUsable)

    let unfetched = HarnessFallbackEvaluator.evaluate(
      kind: .codex, model: "gpt-5.4", policy: Fixture.policy(reserved: reserved))
    XCTAssertEqual(unfetched.unavailability, .reserved(poolIds: ["codex"]))
  }
}
