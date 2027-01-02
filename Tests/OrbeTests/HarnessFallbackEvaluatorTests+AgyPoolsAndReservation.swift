import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessFallbackEvaluatorTests {
  private typealias Fixture = HarnessFallbackFixtures

  func testAgyReservationScopesSameFamilyPoolsAndSurvivesLabelOrGenericExpiry() throws {
    let split = Fixture.quota(
      .agy,
      pools: [
        Fixture.pool("gemini-pro", fiveHour: 10),
        Fixture.pool("gemini-flash", fiveHour: 10),
      ])
    let reservePro: Set<HarnessQuotaPoolKey> = [.init(kind: .agy, poolId: "gemini-pro")]
    XCTAssertEqual(
      HarnessFallbackEvaluator.evaluate(
        kind: .agy, model: "gemini-pro",
        policy: Fixture.policy(reserved: reservePro, quotas: [split])
      ).unavailability,
      .reserved(poolIds: ["gemini-pro"]))
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(
        kind: .agy, model: "gemini-flash",
        policy: Fixture.policy(reserved: reservePro, quotas: [split])
      ).isUsable)

    let expiredLabel3p = HarnessQuotaPool(
      id: "group_1", label: "Third-Party Models",
      fiveHour: HarnessQuotaWindow(
        usedFraction: 0.2, resetsAt: Fixture.now.addingTimeInterval(-1), status: nil),
      weekly: nil)
    let expiredLabelQuota = Fixture.quota(.agy, pools: [expiredLabel3p])
    let reserveLabel: Set<HarnessQuotaPoolKey> = [.init(kind: .agy, poolId: "group_1")]
    XCTAssertEqual(
      HarnessFallbackEvaluator.evaluate(
        kind: .agy, model: "claude-sonnet-4",
        policy: Fixture.policy(reserved: reserveLabel, quotas: [expiredLabelQuota])
      ).unavailability,
      .reserved(poolIds: ["group_1"]))
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(
        kind: .agy, model: "gemini-pro",
        policy: Fixture.policy(reserved: reserveLabel, quotas: [expiredLabelQuota])
      ).isUsable)

    let expiredGeneric = HarnessQuotaPool(
      id: "default", label: nil,
      fiveHour: HarnessQuotaWindow(
        usedFraction: 0.2, resetsAt: Fixture.now.addingTimeInterval(-1), status: nil),
      weekly: nil)
    let expiredGenericQuota = Fixture.quota(.agy, pools: [expiredGeneric])
    let reserveGeneric: Set<HarnessQuotaPoolKey> = [.init(kind: .agy, poolId: "default")]
    XCTAssertEqual(
      HarnessFallbackEvaluator.evaluate(
        kind: .agy, model: "gemini-pro",
        policy: Fixture.policy(reserved: reserveGeneric, quotas: [expiredGenericQuota])
      ).unavailability,
      .reserved(poolIds: ["default"]))
  }

  func testCodexBaseReservationProtectsModelAfterDedicatedPoolExpires() throws {
    let activeBase = Fixture.pool("codex", fiveHour: 20)
    let activeDedicated = Fixture.pool("gpt-5.4", fiveHour: 20)
    let expiredDedicated = HarnessQuotaPool(
      id: "gpt-5.4", label: nil,
      fiveHour: HarnessQuotaWindow(
        usedFraction: 0.2, resetsAt: Fixture.now.addingTimeInterval(-1), status: nil),
      weekly: nil)
    let reserveBase: Set<HarnessQuotaPoolKey> = [.init(kind: .codex, poolId: "codex")]

    let withActiveDedicated = Fixture.quota(.codex, pools: [activeBase, activeDedicated])
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(
        kind: .codex, model: "gpt-5.4",
        policy: Fixture.policy(reserved: reserveBase, quotas: [withActiveDedicated])
      ).isUsable)

    let withExpiredDedicated = Fixture.quota(.codex, pools: [activeBase, expiredDedicated])
    XCTAssertEqual(
      HarnessFallbackEvaluator.evaluate(
        kind: .codex, model: "gpt-5.4",
        policy: Fixture.policy(reserved: reserveBase, quotas: [withExpiredDedicated])
      ).unavailability,
      .reserved(poolIds: ["codex"]))
  }

  func testManualRetryLimitUsesDirectedCoverageForSubsetAndRejectsAddedPools() throws {
    let proLimit = HarnessAgyManualRetry.PoolLimit(poolId: "gemini-pro", serials: [.fiveHour: 1])
    let flashLimit = HarnessAgyManualRetry.PoolLimit(
      poolId: "gemini-flash", serials: [.fiveHour: 2])
    let single = try XCTUnwrap(HarnessAgyManualRetry.Limit(pools: [proLimit]))
    let both = try XCTUnwrap(HarnessAgyManualRetry.Limit(pools: [proLimit, flashLimit]))

    XCTAssertTrue(single.isCovered(by: both))
    XCTAssertFalse(both.isCovered(by: single))

    let proWindow = try XCTUnwrap(
      HarnessQuotaWindow(usedFraction: 1, resetsAt: nil, status: .exceeded, manualRetrySerial: 1))
    let flashWindow = try XCTUnwrap(
      HarnessQuotaWindow(usedFraction: 1, resetsAt: nil, status: .exceeded, manualRetrySerial: 2))
    let quota = Fixture.quota(
      .agy,
      pools: [
        HarnessQuotaPool(id: "gemini-pro", label: nil, fiveHour: proWindow, weekly: nil),
        HarnessQuotaPool(id: "gemini-flash", label: nil, fiveHour: flashWindow, weekly: nil),
      ])
    let chain = [Fixture.candidate(.codex, "gpt-5.4")]

    XCTAssertEqual(
      HarnessFallbackResolver.resolveRootLaunch(
        kind: .agy, model: "gemini-pro", chain: chain,
        policy: Fixture.policy(quotas: [quota]), retryLimit: both),
      .launch(kind: .agy, model: "gemini-pro", initialModelMode: .required, didFallback: false))
    XCTAssertEqual(
      HarnessFallbackResolver.resolveRootLaunch(
        kind: .agy, model: nil, chain: chain,
        policy: Fixture.policy(quotas: [quota]), retryLimit: single),
      .launch(kind: .codex, model: "gpt-5.4", initialModelMode: .required, didFallback: true))
  }
}
