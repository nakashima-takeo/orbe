import Foundation
import XCTest

@testable import Orbe

extension HarnessFallbackEvaluatorTests {
  private typealias Fixture = HarnessFallbackFixtures

  func testClaudeDefaultEvaluationReflectsModelWeeklyExhaustionThresholdReservationAndOverage() {
    let opusHints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    let exhaustedOpus = Fixture.quota(
      .claude,
      pools: [
        Fixture.pool("plan", fiveHour: 20, weekly: 30, resetsIn: 3_600),
        Fixture.pool("seven_day_opus", weekly: 100, resetsIn: 7_200),
      ],
      overage: Fixture.overage(.claude, availability: .available))

    let evalExhausted = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "default",
      policy: Fixture.policy(quotas: [exhaustedOpus], modelHints: opusHints))
    XCTAssertTrue(evalExhausted.isHardExhausted)
    XCTAssertFalse(evalExhausted.isLaunchable)
    XCTAssertEqual(evalExhausted.applicablePools.map(\.id), ["plan", "seven_day_opus"])
    guard case .quotaReached(_, true, _, let recoveryAt, _) = evalExhausted.unavailability else {
      return XCTFail("上限到達: \(String(describing: evalExhausted.unavailability))")
    }
    XCTAssertEqual(recoveryAt, Fixture.now.addingTimeInterval(7_200))

    let resolved = HarnessFallbackEvaluator.resolve(
      chain: [Fixture.candidate(.claude, "default"), Fixture.candidate(.codex, "gpt-5.4")],
      policy: Fixture.policy(quotas: [exhaustedOpus], modelHints: opusHints))
    XCTAssertEqual(resolved.selected, Fixture.candidate(.codex, "gpt-5.4"))

    let thresholdOpus = Fixture.quota(
      .claude,
      pools: [
        Fixture.pool("plan", fiveHour: 20),
        Fixture.pool("seven_day_opus", weekly: 86),
      ])
    XCTAssertFalse(
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: "default",
        policy: Fixture.policy(
          threshold: .percent85, quotas: [thresholdOpus], modelHints: opusHints)
      ).isLaunchable)

    let reservedKey = HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")
    let uncachedReserved = HarnessFallbackEvaluator.evaluate(
      kind: .claude, model: "default",
      policy: Fixture.policy(reserved: [reservedKey], quotas: [], modelHints: opusHints))
    XCTAssertEqual(uncachedReserved.unavailability, .reserved(poolIds: ["seven_day_opus"]))
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: "default",
        policy: Fixture.policy(reserved: [reservedKey], quotas: [], modelHints: .empty)
      ).isLaunchable, "ヒント無しの default はモデル別温存に巻き込まれない")

    let overageRejected = Fixture.quota(
      .claude,
      pools: [Fixture.pool("plan", fiveHour: 20), Fixture.pool("seven_day_opus", weekly: 100)],
      overage: Fixture.overage(
        .claude, availability: .exhausted, rejectedPoolIds: ["plan", "seven_day_opus"]))
    let overagePolicy = Fixture.policy(
      overage: .afterPlan, quotas: [overageRejected], modelHints: opusHints)
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(kind: .claude, model: "default", policy: overagePolicy)
        .runtimeOverageRejected)
    XCTAssertFalse(
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: "claude-sonnet-4-6", policy: overagePolicy
      ).runtimeOverageRejected)
  }

  func testPolicyContextOverridingClaudeHelpersUpdateOnlyOnNonEmptySource() {
    let opusQuota = Fixture.quota(
      .claude,
      pools: [
        Fixture.pool("plan", fiveHour: 10),
        Fixture.pool("seven_day_opus", weekly: 100),
      ])
    let base = Fixture.policy(
      quotas: [opusQuota],
      modelHints: HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6"))
    let emptyChoice = HarnessModelChoice(configId: "model", currentValue: "default", options: [])
    let undescribedChoice = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [HarnessACPSelectOption(value: "default", name: "Default", description: nil)])

    XCTAssertFalse(
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: "default", policy: base.overridingClaudeChoice(emptyChoice)
      ).isLaunchable, "空の選択肢では元のヒントを保つ")
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: "default", policy: base.overridingClaudeChoice(undescribedChoice)
      ).isLaunchable, "非空の選択肢に description が無ければ古いヒントを上書き解消する")
    XCTAssertFalse(
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: "default", policy: base.overridingClaudeOptions([])
      ).isLaunchable)
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(
        kind: .claude, model: "default",
        policy: base.overridingClaudeOptions([
          HarnessModelCatalogOption(
            value: "default", displayName: "Default", displayValue: "default",
            description: "Sonnet 4.6")
        ])
      ).isLaunchable)
  }
}
