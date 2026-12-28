import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func assertRecoveryAfterClaudeSuppression(
    model: String = "default",
    isManual: Bool = false,
    expectedKind: HarnessAgentKind = .claude,
    overage: HarnessOveragePolicy = .never,
    failingAgy: AsyncGate? = nil,
    _ trigger: (HarnessRuntime, HarnessHub, HarnessFallbackWorld) -> Void
  ) throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      failingAgy?.release()
      Support.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let candidate = Support.fake(.claude, model)
    let world = HarnessFallbackWorld(chain: [candidate, Support.fake(.codex)])
    world.overagePolicy = overage
    runtime.usageStore.now = { world.now }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(world.now.addingTimeInterval(900))
    var launches = 0
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            if kind == .agy, let failingAgy {
              _ = await failingAgy.wait()
              throw HarnessAdapterError.adapterNotInstalled(kind)
            }
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            launches += 1
            let behavior = model == "default" ? "" : "sonnet"
            return HarnessAdapterCommand(
              executable: script,
              arguments: ["Opus 4.6", reset, launches == 1 ? "100" : "10", "", behavior])
          }))
    }
    installRegistryWorld(world, on: hub, registry: registry)
    hub.submitHuman("!say 初回")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.codex)
    world.exhaust(.claude)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "回復待ちへの移行")
    world.recover(.claude)
    runtime.notifyFallbackPolicyChanged(.usage(.claude, isManual: isManual))
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "未回復による再予約")
    XCTAssertEqual(launches, 1)
    XCTAssertEqual(hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [candidate.key])
    XCTAssertEqual(hub.rootSession.recoveryWait?.baselineUsable[candidate.key], false)

    trigger(runtime, hub, world)
    pumpMain(until: { hub.rootSession.pumpTask == nil }, timeout: Support.timeout, "回復候補の再確認")
    XCTAssertEqual(Probe.outcomes(hub).count, 2)
    XCTAssertEqual(launches, expectedKind == .claude ? 2 : 1)
    XCTAssertEqual(hub.rootSession.kind, expectedKind)
    if expectedKind == .claude { XCTAssertEqual(hub.rootSession.currentModel, model) }
    if expectedKind == .codex {
      XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("待機"))
    }
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), expectedKind == .claude ? [.claude] : [])
    XCTAssertEqual(Probe.deliveredCount(hub), 2)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func testAutomaticCodexRecoverySkipsSuppressedClaudeDefault() throws {
    try assertRecoveryAfterClaudeSuppression(expectedKind: .codex) { runtime, hub, world in
      world.recover(.claude)
      runtime.notifyFallbackPolicyChanged(.usage(.claude))
      XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
      world.recover(.codex)
      runtime.notifyFallbackPolicyChanged(.usage(.codex))
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.pendingProbe, .policyChange(.init(.usage(.codex))))
    }
  }

  func testCodexCreditsResumeUndeliveredInputWithoutRestartingSuppressedClaude() throws {
    try assertRecoveryAfterClaudeSuppression(
      expectedKind: .codex, overage: .afterPlan
    ) { runtime, hub, world in
      world.recover(.claude)
      runtime.notifyFallbackPolicyChanged(.usage(.claude))
      XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
      world.quotas[.codex] = HarnessFallbackFixtures.quota(
        .codex, pools: world.quotas[.codex]?.pools ?? [],
        overage: HarnessFallbackFixtures.overage(.codex, availability: .available))
      let current = hub.evaluateCurrent(hub.rootSession, policy: world.context.policy)
      XCTAssertFalse(current.isUsable)
      XCTAssertTrue(current.canFallbackToOverage)
      runtime.notifyFallbackPolicyChanged(.usage(.codex))
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.pendingProbe, .policyChange(.init(.usage(.codex))))
    }
  }

  func testModelOptionsJoiningPendingAutomaticCodexRecoveryReconsidersClaude() throws {
    try assertRecoveryAfterClaudeSuppression { runtime, hub, world in
      world.recover(.claude)
      world.recover(.codex)
      runtime.performBatchedFallbackPolicyChanges {
        runtime.notifyFallbackPolicyChanged(.usage(.codex))
        runtime.notifyFallbackPolicyChanged(.modelOptions(.claude))
      }
      guard case .policyChange(let changes) = hub.rootSession.recoveryWait?.pendingProbe else {
        return XCTFail("使用量とモデル候補の変更による再確認が未予約")
      }
      XCTAssertTrue(changes.hasUsageTrigger)
      XCTAssertTrue(changes.evaluates(Support.fake(.codex).key))
      XCTAssertFalse(changes.preservesSuppression(of: Support.fake(.claude, "default").key))
    }
  }

  func testManualRefreshReleasesEachKindWhileUsageProbeIsPending() throws {
    try assertUsageSuppressionReleasedDuringRetry(isRunning: false)
  }

  func testManualRefreshReleasesEachKindWhileUsageProbeIsRunning() throws {
    try assertUsageSuppressionReleasedDuringRetry(isRunning: true)
  }

  private func assertUsageSuppressionReleasedDuringRetry(isRunning: Bool) throws {
    let manual = HarnessFallbackPolicyChangeReason.usage(.claude, isManual: true)
    let codex = HarnessFallbackPolicyChangeReason.usage(.codex, isManual: true)
    let adapter = HarnessFallbackPolicyChangeReason.adapterConfiguration([.claude])
    for changes in [[manual, codex], [codex, manual], [adapter, codex]] {
      let gate = AsyncGate()
      try assertRecoveryAfterClaudeSuppression(failingAgy: gate) { runtime, hub, world in
        world.chain.append(Support.fake(.agy))
        runtime.notifyFallbackPolicyChanged(.usage(.agy))
        XCTAssertNotNil(hub.rootSession.recoveryWait?.pendingProbe)
        if isRunning {
          pumpMain(until: { gate.hasEntered }, "下位候補の起動")
          let candidate = Support.fake(.claude, "default")
          XCTAssertTrue(hub.rootSession.fallbackCycle.hasTried(candidate))
          XCTAssertFalse(hub.rootSession.fallbackCycle.isRuntimeExceeded(candidate))
          XCTAssertNil(hub.rootSession.fallbackCycle.failureReasons[candidate.key])
        }
        for change in changes { runtime.notifyFallbackPolicyChanged(change) }
        XCTAssertEqual(hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [])
        gate.release()
        pumpMain(until: { hub.rootSession.pumpTask == nil }, "下位候補の失敗後の再予約")
        XCTAssertTrue(gate.hasEntered)
        XCTAssertEqual(
          hub.rootSession.recoveryWait?.detail.candidates.first?.reason.isRecoverableQuota, true)
        self.assertAutomaticUsageRecovery(runtime, hub, world)
      }
    }
  }

  func testSuppressedUsagePreservesModelOptionsRecoveryInSameBatch() throws {
    try assertRecoveryAfterClaudeSuppression { runtime, hub, world in
      world.recover(.claude)
      runtime.performBatchedFallbackPolicyChanges {
        runtime.notifyFallbackPolicyChanged(
          .modelOptions(.claude), targetHubIds: [ObjectIdentifier(hub)])
        runtime.notifyFallbackPolicyChanged(.usage(.claude))
      }
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.pendingProbe, .policyChange(.init(.modelOptions(.claude))))
    }
  }

  func testSuppressedUsagePreservesLaterSettingsRecovery() throws {
    try assertRecoveryAfterClaudeSuppression { runtime, hub, world in
      world.recover(.claude)
      runtime.notifyFallbackPolicyChanged(.usage(.claude))
      XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.baselineUsable[Support.fake(.claude, "default").key], false)
      runtime.notifyFallbackSettingsChanged()
      XCTAssertEqual(hub.rootSession.recoveryWait?.pendingProbe, .policyChange(.init(.settings)))
    }
  }

  func testSuppressedClaudeRetainsSwitchFailureWhenAgyAlsoFails() throws {
    let registry = HarnessHubRegistry()
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let candidate = Support.fake(.claude, "default")
    var attempts: [HarnessAgentKind] = []
    let (hub, world) = try startHub(
      kind: .codex, chain: [candidate, Support.fake(.agy)],
      launcher: { kind in
        if kind == .codex { return try await Support.fakeLauncher()(kind) }
        attempts.append(kind)
        guard attempts.count == 1 else { throw HarnessAdapterError.adapterNotInstalled(kind) }
        return HarnessAdapterCommand(executable: script, arguments: ["Opus 4.6", reset])
      })
    defer { Support.shutdown(hub) }
    installRegistryWorld(world, on: hub, registry: registry)
    for kind in HarnessAgentKind.allCases { world.exhaust(kind) }
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "全候補の回復待ち")
    world.recover(.claude)
    hub.handleFallbackPolicyChange(.usage(.claude))
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "Claude の未回復確認")
    XCTAssertEqual(hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [candidate.key])
    world.recover(.claude)
    hub.handleFallbackPolicyChange(.usage(.claude))
    hub.handleFallbackPolicyChange(.settings)
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "設定変更後の Claude 起動失敗")
    guard case .switchFailed = hub.rootSession.recoveryWait?.detail.candidates.first?.reason else {
      return XCTFail("Claude の切替失敗が記録されていません。")
    }
    world.recover(.agy)
    hub.handleFallbackPolicyChange(.usage(.agy))
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "agy の起動失敗")
    XCTAssertEqual(attempts, [.claude, .claude, .agy])
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    let stopped = try XCTUnwrap(hub.rootExhaustedStopBanner)
    XCTAssertEqual(stopped.candidates.map(\.kind), [.claude, .agy])
    for item in stopped.candidates {
      guard case .switchFailed = item.reason else { return XCTFail("切替失敗以外の停止理由") }
    }
  }

  func testUnrelatedUsageKeepsSuppressionUntilManualClaudeRefresh() throws {
    try assertRecoveryAfterClaudeSuppression { runtime, hub, world in
      runtime.notifyFallbackPolicyChanged(.usage(.codex))
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer,
        [Support.fake(.claude, "default").key])
      world.recover(.claude)
      runtime.notifyFallbackPolicyChanged(.usage(.claude))
      XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
      runtime.usageStore.refresh(kinds: [.claude], isManual: true)
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.pendingProbe,
        .policyChange(.init(.usage(.claude, isManual: true))))
    }
  }

  func testTimerAllowsSubsequentAutomaticUsageRecovery() throws {
    try assertRecoveryAfterClaudeSuppression { runtime, hub, world in
      world.fireLatestTimer()
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "未回復の定期確認")
      XCTAssertEqual(hub.rootSession.recoveryWait?.backoffStep, 1)
      self.assertAutomaticUsageRecovery(runtime, hub, world)
    }
  }

  func testManualRefreshAllowsSubsequentAutomaticUsageRecovery() throws {
    try assertRecoveryAfterClaudeSuppression(isManual: true) { runtime, hub, world in
      runtime.usageStore.refresh(kinds: [.claude], isManual: true)
      self.assertAutomaticUsageRecovery(runtime, hub, world)
    }
  }

  func testAdapterChangeAllowsSubsequentAutomaticUsageRecovery() throws {
    try assertRecoveryAfterClaudeSuppression { runtime, hub, world in
      runtime.notifyFallbackPolicyChanged(.adapterConfiguration([.claude]))
      self.assertAutomaticUsageRecovery(runtime, hub, world)
    }
  }

  private func assertAutomaticUsageRecovery(
    _ runtime: HarnessRuntime, _ hub: HarnessHub, _ world: HarnessFallbackWorld
  ) {
    XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
    XCTAssertEqual(hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [])
    world.recover(.claude)
    runtime.notifyFallbackPolicyChanged(.usage(.claude))
    XCTAssertEqual(
      hub.rootSession.recoveryWait?.pendingProbe, .policyChange(.init(.usage(.claude))))
  }

  func testFailedStaleClaudeLaunchRetriesBeforeLowerPriorityCodex() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    var launches: [HarnessAgentKind] = []
    let oldLaunch = AsyncGate()
    defer { oldLaunch.release() }
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .agy, model: "fake-small",
          launcher: { kind in
            if kind != .agy { launches.append(kind) }
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            if launches.count == 1 {
              _ = await oldLaunch.wait(resumeOnCancel: false)
              throw HarnessAdapterError.adapterNotInstalled(.claude)
            }
            return HarnessAdapterCommand(
              executable: script, arguments: ["Sonnet 4.6", reset, "10"])
          }))
    }
    let world = HarnessFallbackWorld(chain: [
      Support.fake(.claude, "default"), Support.fake(.codex),
    ])
    installRegistryWorld(world, on: hub, registry: registry)
    hub.submitHuman("!say 初回")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    for kind in HarnessAgentKind.allCases { world.exhaust(kind) }
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "回復待ちへの移行")
    world.recover(.claude)
    world.recover(.codex)
    world.fireLatestTimer()
    pumpMain(until: { oldLaunch.hasEntered }, "変更前の接続開始")
    registry.broadcastFallbackPolicyChange(.adapterConfiguration([.claude]))
    XCTAssertTrue(oldLaunch.wasCancelled)
    oldLaunch.release()
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(launches, [.claude, .claude])
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.claude])
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func testInterruptedTimerSchedulesFutureProbeWhenAllCandidatesAreBlocked() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let candidate = Support.fake(.claude, "default")
    let world = HarnessFallbackWorld(chain: [candidate])
    var launches = 0
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            launches += 1
            world.exhaust(.claude)
            registry.broadcastFallbackPolicyChange(.adapterConfiguration([.claude]))
            throw HarnessAdapterError.adapterNotInstalled(.claude)
          }))
    }
    world.install(on: hub)
    world.exhaust(.codex)
    world.exhaust(.claude, resetsIn: nil)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "回復待ちへの移行")
    let firedAt = try XCTUnwrap(world.pendingTimers.first?.fireAt)
    world.now = firedAt.addingTimeInterval(1)
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "構成変更後の定期確認の再予約")
    XCTAssertEqual(launches, 1)
    XCTAssertEqual(world.refreshRequests, [[.claude]])
    XCTAssertEqual(hub.rootSession.recoveryWait?.backoffStep, 0)
    XCTAssertEqual(
      world.pendingTimers.map(\.fireAt), [HarnessFallbackFixtures.now.addingTimeInterval(3605)])
    XCTAssertGreaterThan(try XCTUnwrap(hub.rootSession.recoveryWait?.nextProbeAt), world.now)
  }
}
