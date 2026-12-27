import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testDormantChildUsesVerifiedOpusResetAfterCodexLaunchFailure() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let gate = AsyncGate()
    defer {
      gate.release()
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    let reset = HarnessFallbackFixtures.now.addingTimeInterval(900)
    let script = try makeClaudeDefaultQuotaScript()
    try openLiveSonnet(in: runtime, script: script)
    let other = try XCTUnwrap(runtime.hubRegistry.activeHubs.first)
    let hub = try openHubWithDormantSonnet(in: runtime, script: script, reset: reset, gate: gate)
    let sonnet = Support.fake(.claude, "claude-sonnet-4-6")
    let world = installSharedQuota(on: hub, in: runtime)
    world.chain = [sonnet, Support.fake(.codex, "m1")]
    world.exhaust(.codex)
    hub.submitHuman(try Support.toolLine("Agent", ["cli": "claude", "prompt": "初回"]))
    pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "子の回復待ち")
    let child = try XCTUnwrap(hub.sessionById["s2"])
    XCTAssertEqual(child.currentModel, sonnet.model)
    try XCTUnwrap(child.connection).terminateSignalSync()
    pumpMain(until: { child.process == .none }, "子の接続終了")
    world.reserved = [.init(kind: .claude, poolId: "seven_day_sonnet")]
    hub.handleFallbackPolicyChange(.config(.reservedPools))
    Support.awaitMainVoid { await runtime.usageStore.refresh(kinds: [.claude]).value }
    XCTAssertEqual(child.recoveryWait?.detail.candidates.first?.reason, .poolReserved)
    world.reserved = []
    world.overagePolicy = .afterPlan
    world.recover(.codex)
    hub.handleFallbackPolicyChange(.config(.reservedPools))
    pumpMain(until: { gate.hasEntered }, "既定モデルの確認後の Codex 起動")
    XCTAssertEqual(child.fallbackCycle.verifiedModels[sonnet.key] ?? nil, "default")
    XCTAssertEqual(runtime.usageStore.quota(for: .claude).overage?.availability, .available)
    other.onSessionUsageSignal(
      .claudeRateLimitReceived(
        .init(rateLimitType: "overage", status: .exceeded, utilization: 1, resetsAt: nil)))
    XCTAssertEqual(runtime.usageStore.quota(for: .claude).overage?.availability, .exhausted)
    XCTAssertNil(child.recoveryWait?.deferredPolicyChange)
    gate.release()
    pumpMain(until: { child.pumpTask == nil }, "Codex の起動失敗後の再予約")
    let wait = try XCTUnwrap(child.recoveryWait)
    XCTAssertEqual(wait.detail.candidates.map(\.model), [sonnet.model, "m1"])
    XCTAssertEqual(
      wait.detail.candidates.first?.reason,
      .quotaExhausted(poolLabel: "Opus 7d", resetAtMs: reset.millisSince1970))
    guard case .switchFailed = wait.detail.candidates.last?.reason else {
      return XCTFail("Codex の切替失敗が未記録")
    }
    XCTAssertEqual(wait.earliestRecoveryAt, reset)
    XCTAssertEqual(world.pendingTimers.map(\.fireAt), [reset.addingTimeInterval(5)])
    XCTAssertTrue(Probe.outcomes(hub, "s2").isEmpty)
    XCTAssertFalse(child.stopped)
  }

  private func openHubWithDormantSonnet(
    in runtime: HarnessRuntime, script: String, reset: Date, gate: AsyncGate
  ) throws -> HarnessHub {
    let resetText = iso8601String(reset)
    var launches = 0
    return try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          kind: .agy, model: "fake-small",
          launcher: { kind in
            if kind == .agy { return try await Support.fakeLauncher()(kind) }
            if kind == .codex {
              _ = await gate.wait()
              throw HarnessAdapterError.adapterNotInstalled(kind)
            }
            launches += 1
            let arguments =
              launches == 1
              ? ["Sonnet 4.6", resetText, "10", "", "saved-sonnet"]
              : ["Opus 4.6", resetText, "100", "", "default-only-overage"]
            return HarnessAdapterCommand(executable: script, arguments: arguments)
          }))
    }
  }

  func testVerifiedPlanResumesAfterHigherPriorityCodexFailure() throws {
    try assertVerifiedPlanYield(codexModels: ["m1"], overage: false)
  }

  func testVerifiedPlanResumesAfterTwoHigherPriorityCodexFailures() throws {
    try assertVerifiedPlanYield(codexModels: ["m1", "m2"], overage: false)
  }

  func testVerifiedOverageResumesAfterTwoHigherPriorityCodexFailures() throws {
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
                XCTAssertEqual(
                  ledger.yieldedPairs, [.init(from: candidate.key, to: world.chain[0].key)])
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
            let used = overage ? "100" : "10"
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
    let expected: [HarnessAgentKind] =
      codexModels.flatMap { _ in
        [HarnessAgentKind.claude, .codex]
      } + [.claude]
    XCTAssertEqual(attempts, expected)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toModel), ["default"])
    XCTAssertEqual(Probe.deliveredCount(hub), 2)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertNil(hub.rootExhaustedStopBanner)
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func testMutualYieldCommitsVerifiedPlan() throws {
    try assertMutualYield(overageOnly: false)
  }

  func testMutualYieldRecordsVerifiedOpusResetAndAllowsManualRefresh() throws {
    try assertMutualYield(overageOnly: true)
  }

  private func assertMutualYield(overageOnly: Bool) throws {
    let sonnet = Support.fake(.claude, "claude-sonnet-4-6")
    let opus = Support.fake(.claude, "default")
    let script = try makeClaudeDefaultQuotaScript()
    let reset = HarnessFallbackFixtures.now.addingTimeInterval(900)
    let resetText = iso8601String(reset)
    var launches = 0
    weak var session: HarnessSession?
    let (hub, world) = try startHub(
      kind: .codex, chain: [sonnet, opus],
      launcher: { kind in
        guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
        launches += 1
        if launches == 3 {
          let ledger = try XCTUnwrap(session?.fallbackCycle)
          XCTAssertTrue(ledger.isRuntimeExceeded(opus))
          XCTAssertEqual(ledger.yieldedPairs, [.init(from: sonnet.key, to: opus.key)])
          throw HarnessAdapterError.adapterNotInstalled(kind)
        }
        let used = launches == 1 || (overageOnly && launches == 2) ? "100" : "10"
        let behavior = launches == 1 ? "sonnet-overage" : "overage"
        return HarnessAdapterCommand(
          executable: script, arguments: ["Opus 4.6", resetText, used, "", behavior])
      })
    defer { Support.shutdown(hub) }
    session = hub.rootSession
    installRegistryWorld(world, on: hub, registry: HarnessHubRegistry())
    enterWaitWithExhaustedQuotas(hub, world)
    world.overagePolicy = .afterPlan
    world.recover(.claude)
    hub.handleFallbackPolicyChange(.usage(.claude))
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "相互に優先した候補の確定")
    if overageOnly {
      let wait = try XCTUnwrap(hub.rootSession.recoveryWait)
      XCTAssertEqual(launches, 3)
      XCTAssertEqual(
        wait.detail.candidates.last?.reason,
        .quotaExhausted(poolLabel: "Opus 7d", resetAtMs: reset.millisSince1970))
      XCTAssertEqual(wait.excludedUntilTimer, [sonnet.key])
      XCTAssertEqual(wait.excludedFromUsageProbeUntilTimer, [opus.key])
      XCTAssertEqual(wait.baselineUsable[opus.key], false)
      XCTAssertEqual(world.pendingTimers.map(\.fireAt), [reset.addingTimeInterval(5)])
      world.recover(.claude)
      hub.handleFallbackPolicyChange(.usage(.claude, isManual: true))
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "手動更新後の再確認")
    }
    XCTAssertEqual(launches, overageOnly ? 4 : 2)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toModel), [opus.model])
    XCTAssertEqual(Probe.deliveredCount(hub), 2)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }
}
