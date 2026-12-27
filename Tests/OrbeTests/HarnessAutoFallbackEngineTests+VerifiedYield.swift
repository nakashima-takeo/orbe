import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testVerifiedPlanResumesAfterHigherPriorityCodexFailure() throws {
    try assertVerifiedPlanYield(codexModels: ["m1"], overage: false)
  }

  func testSecondYieldEndsWithCurrentPlanSelectionReason() throws {
    try assertVerifiedPlanYield(codexModels: ["m1", "m2"], overage: false)
  }

  func testSecondYieldKeepsVerifiedOpusResetInsteadOfPreviousReset() throws {
    try assertVerifiedPlanYield(codexModels: ["m1", "m2"], overage: true)
  }

  private func assertVerifiedPlanYield(codexModels: [String], overage: Bool) throws {
    let candidate = Support.fake(.claude, "default")
    let world = HarnessFallbackWorld(
      chain: codexModels.map { Support.fake(.codex, $0) } + [candidate])
    world.overagePolicy = overage ? .afterPlan : .never
    let script = try makeClaudeDefaultQuotaScript()
    let reset = world.now.addingTimeInterval(900)
    let resetText = iso8601String(reset)
    var attempts: [HarnessAgentKind] = []
    weak var session: HarnessSession?
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .agy, model: "fake-small",
          launcher: { kind in
            guard kind != .agy else { return try await Support.fakeLauncher()(kind) }
            attempts.append(kind)
            if kind == .codex {
              if attempts.count == 2 {
                let ledger = try XCTUnwrap(session?.fallbackCycle)
                XCTAssertEqual(ledger.yieldedCandidates, [candidate.key])
                XCTAssertFalse(ledger.hasTried(candidate))
                XCTAssertFalse(ledger.isRuntimeExceeded(candidate))
                XCTAssertNil(ledger.failureReasons[candidate.key])
              }
              throw HarnessAdapterError.adapterNotInstalled(kind)
            }
            if attempts.count == 1 {
              world.quotas[.codex] = HarnessFallbackFixtures.quota(
                .codex,
                pools: [
                  HarnessFallbackFixtures.pool(HarnessQuotaPool.codexBasePoolId, fiveHour: 100),
                  HarnessFallbackFixtures.pool("m1", fiveHour: 10),
                ])
            } else {
              world.recover(.codex)
            }
            let used = overage && attempts.count > 1 ? "100" : "10"
            return HarnessAdapterCommand(
              executable: script, arguments: ["Opus 4.6", resetText, used, "", "overage"])
          }))
    }
    defer { Support.shutdown(hub) }
    session = hub.rootSession
    installRegistryWorld(world, on: hub, registry: HarnessHubRegistry())
    enterWaitWithExhaustedQuotas(hub, world)
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "定額枠の再評価後の候補選択")
    if codexModels.count == 1 {
      XCTAssertEqual(attempts, [.claude, .codex, .claude])
      XCTAssertEqual(Probe.handoffs(hub).map(\.toModel), ["default"])
      XCTAssertEqual(Probe.deliveredCount(hub), 2)
      XCTAssertFalse(Probe.isWaitingRecovery(hub))
      XCTAssertNil(hub.rootExhaustedStopBanner)
      XCTAssertTrue(world.pendingTimers.isEmpty)
    } else {
      XCTAssertEqual(attempts, [.claude, .codex, .claude, .codex])
      try assertSecondYieldReason(hub, world, overage: overage, reset: reset)
    }
  }

  private func assertSecondYieldReason(
    _ hub: HarnessHub, _ world: HarnessFallbackWorld, overage: Bool, reset: Date
  ) throws {
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    if overage {
      let wait = try XCTUnwrap(hub.rootSession.recoveryWait)
      XCTAssertEqual(
        wait.detail.candidates.last?.reason,
        .quotaExhausted(poolLabel: "Opus 7d", resetAtMs: reset.millisSince1970))
      XCTAssertEqual(world.pendingTimers.map(\.fireAt), [reset.addingTimeInterval(5)])
    } else {
      XCTAssertEqual(
        hub.rootExhaustedStopBanner?.candidates.last?.reason,
        .switchFailed(detail: HarnessMessages.higherPriorityPlanSelected))
      XCTAssertFalse(Probe.isWaitingRecovery(hub))
      XCTAssertTrue(world.pendingTimers.isEmpty)
    }
  }
}
