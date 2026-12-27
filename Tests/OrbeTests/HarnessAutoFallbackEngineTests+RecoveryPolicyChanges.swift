import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testReaddedSuppressedClaudeDefaultTriggersRecoveryProbe() throws {
    try withSuppressedDefault(expectedAttempts: [.claude, .claude]) { runtime, hub, _ in
      let store = runtime.configStore
      let claude = Support.fake(.claude, "default")
      let codex = Support.fake(.codex)
      try store.setGlobalFallbackPriority([codex])
      let removed = try XCTUnwrap(hub.rootSession.recoveryWait)
      XCTAssertFalse(removed.excludedFromUsageProbeUntilTimer.contains(claude.key))
      XCTAssertNil(removed.baselineUsable[claude.key])
      XCTAssertEqual(removed.detail.candidates.map(\.kind), [.codex])

      try store.setGlobalFallbackPriority([codex, claude])
      let pending = hub.rootSession.recoveryWait?.pendingProbe
      XCTAssertEqual(pending, .policyChange(.init(.config(.fallbackPriorities))))
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "再追加した候補の前倒し再確認")
      let wait = try XCTUnwrap(hub.rootSession.recoveryWait)
      let candidate = try XCTUnwrap(wait.detail.candidates.first { $0.kind == .claude })
      XCTAssertEqual(candidate.model, claude.model)
      guard case .switchFailed = candidate.reason else {
        return XCTFail("再追加後の切替失敗が未反映です。\(candidate.reason)")
      }
    }
  }

  func testPriorityChangesKeepSuppressedClaudeDefault() throws {
    try withSuppressedDefault(expectedAttempts: [.claude, .agy]) { runtime, hub, gate in
      let store = runtime.configStore
      let claude = Support.fake(.claude, "default")
      let codex = Support.fake(.codex)
      try store.setGlobalFallbackPriority([codex, claude])
      XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
      try store.setGlobalFallbackPriority([claude])
      XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
      try store.setGlobalFallbackPriority([claude, Support.fake(.agy)])
      let pending = try XCTUnwrap(hub.rootSession.recoveryWait?.pendingProbe)
      XCTAssertEqual(pending, .policyChange(.init(.config(.fallbackPriorities))))
      pumpMain(until: { gate.hasEntered }, "追加候補の起動")
      XCTAssertEqual(hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [claude.key])
      XCTAssertNil(hub.rootSession.fallbackCycle.failureReasons[claude.key])
      gate.release()
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "追加候補の切替失敗後の再予約")
      XCTAssertTrue(Probe.isWaitingRecovery(hub))
      XCTAssertEqual(hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [claude.key])
    }
  }

  func testNoteChangesNeitherRequestRecoveryNorDeferExhaustedStop() throws {
    try withSuppressedDefault(expectedAttempts: [.claude, .claude, .agy]) { runtime, hub, gate in
      let store = runtime.configStore
      func noted(_ note: String) -> HarnessFallbackCandidate {
        HarnessFallbackCandidate(kind: .claude, model: "default", note: note)
      }
      let revision = runtime.policySignals.revision
      var reasons: [HarnessFallbackPolicyChangeReason] = []
      runtime.onFallbackPolicyChanged = { reasons.append($0) }
      try store.setGlobalFallbackPriority([noted("設計"), Support.fake(.codex)])
      XCTAssertEqual(runtime.policySignals.revision, revision + 1)
      XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
      XCTAssertTrue(reasons.isEmpty)

      let agy = Support.fake(.agy)
      try store.setGlobalFallbackPriority([noted("設計"), agy])
      let pending = try XCTUnwrap(hub.rootSession.recoveryWait?.pendingProbe)
      try store.setGlobalFallbackPriority([noted("実装"), agy])
      XCTAssertEqual(hub.rootSession.recoveryWait?.pendingProbe, pending)
      XCTAssertEqual(reasons, [.config(.fallbackPriorities)])

      runtime.notifyFallbackSettingsChanged()
      pumpMain(until: { gate.hasEntered }, "設定変更による再確認中の下位候補起動")
      XCTAssertEqual(hub.rootSession.recoveryWait?.isProbing, true)
      try store.setGlobalFallbackPriority([noted("検証"), agy])
      XCTAssertNil(hub.rootSession.recoveryWait?.deferredPolicyChange)
      XCTAssertEqual(reasons, [.config(.fallbackPriorities), .settings])
      gate.release()
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "全候補の切替失敗による停止")
      XCTAssertFalse(Probe.isWaitingRecovery(hub))
      let stopped = try XCTUnwrap(hub.rootExhaustedStopBanner)
      XCTAssertEqual(stopped.candidates.map(\.kind), [.claude, .agy])
      for candidate in stopped.candidates {
        guard case .switchFailed = candidate.reason else { return XCTFail("切替失敗以外の停止理由") }
      }
    }
  }

  private func withSuppressedDefault(
    expectedAttempts: [HarnessAgentKind],
    _ check: (HarnessRuntime, HarnessHub, AsyncGate) throws -> Void
  ) throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let gate = AsyncGate()
    defer {
      gate.release()
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let claude = Support.fake(.claude, "default")
    try runtime.configStore.setGlobalFallbackPriority([claude, Support.fake(.codex)])
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    var attempts: [HarnessAgentKind] = []
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            if kind == .codex { return try await Support.fakeLauncher()(kind) }
            attempts.append(kind)
            if attempts == [.claude] {
              return HarnessAdapterCommand(
                executable: script, arguments: ["Opus 4.6", reset, "100"])
            }
            if kind == .agy { _ = await gate.wait() }
            throw HarnessAdapterError.adapterNotInstalled(kind)
          }))
    }
    let world = HarnessFallbackWorld(chain: [])
    world.install(on: hub)
    hub.fallbackLaunchContextProvider = {
      world.quotas[.claude] = runtime.usageStore.quota(for: .claude)
      return .init(config: runtime.configStore.snapshot(), policy: world.context.policy)
    }
    world.exhaust(.codex)
    publishExhaustion("plan", in: runtime)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "全候補の回復待ち")
    for type in ["five_hour", "seven_day_opus"] {
      runtime.usageStore.handleSignal(
        .claudeRateLimitReceived(
          .init(rateLimitType: type, status: nil, utilization: 0.1, resetsAt: nil)))
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "使用量更新後の再確認")
    }
    let wait = try XCTUnwrap(hub.rootSession.recoveryWait)
    XCTAssertEqual(wait.excludedFromUsageProbeUntilTimer, [claude.key])
    XCTAssertEqual(wait.baselineUsable[claude.key], false)
    let policy = try XCTUnwrap(hub.fallbackPlan(for: hub.rootSession)?.policy)
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(kind: .claude, model: "default", policy: policy)
        .isLaunchable)
    XCTAssertEqual(attempts, [.claude])
    try check(runtime, hub, gate)
    XCTAssertEqual(attempts, expectedAttempts)
  }

  func testManualClaudeRefreshDuringFailedAgyProbeRechecksSharedQuota() throws {
    let gate = AsyncGate()
    let candidate = Support.fake(.claude, "default")
    var rescheduled = false
    try assertRecoveryAfterClaudeSuppression(failingAgy: gate) { runtime, hub, world in
      world.recover(.claude)
      world.chain.append(Support.fake(.agy))
      runtime.notifyFallbackPolicyChanged(.usage(.agy))
      pumpMain(until: { gate.hasEntered }, "agy の起動")
      XCTAssertTrue(hub.rootSession.fallbackCycle.hasTried(candidate))
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [candidate.key])
      runtime.notifyFallbackPolicyChanged(.usage(.claude, isManual: true))
      XCTAssertEqual(hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [])
      _ = hub.addObserver { [weak hub] event in
        guard case .sessionsChanged = event, let wait = hub?.rootSession.recoveryWait,
          wait.deferredPolicyChange != nil, case .switchFailed = wait.detail.candidates.last?.reason
        else { return }
        rescheduled = true
        XCTAssertEqual(wait.baselineUsable[candidate.key], false)
        XCTAssertFalse(wait.excludedUntilTimer.contains(candidate.key))
      }
      gate.release()
    }
    XCTAssertTrue(rescheduled)
  }

  func testPendingChangesRecheckSuppressedSonnetInEitherOrder() throws {
    try assertCombinedChangesRecheckSonnet(isRunning: false)
  }

  func testDeferredChangesRecheckSuppressedSonnetInEitherOrder() throws {
    try assertCombinedChangesRecheckSonnet(isRunning: true)
  }

  private func assertCombinedChangesRecheckSonnet(isRunning: Bool) throws {
    let broad: [HarnessFallbackPolicyChangeReason] = [
      .settings, .config(.reservedPools), .usage(.claude, isManual: true),
    ]
    let other: [HarnessFallbackPolicyChangeReason] = [
      .modelOptions(.claude), .adapterConfiguration([.codex]),
    ]
    for first in broad {
      for second in other {
        try assertSonnetRecovery([first, second], isRunning: isRunning)
        try assertSonnetRecovery([second, first], isRunning: isRunning)
      }
    }
  }

  private func assertSonnetRecovery(
    _ reasons: [HarnessFallbackPolicyChangeReason], isRunning: Bool
  ) throws {
    let gate = AsyncGate()
    let sonnet = Support.fake(.claude, "claude-sonnet-4-6")
    let manual = reasons.contains(.usage(.claude, isManual: true))
    try assertRecoveryAfterClaudeSuppression(
      model: sonnet.model, failingAgy: gate
    ) { runtime, hub, world in
      world.chain.insert(Support.fake(.claude, "default"), at: 1)
      world.reserved = [.init(kind: .claude, poolId: "seven_day_opus")]
      world.chain.append(Support.fake(.agy))
      world.recover(.claude)
      runtime.notifyFallbackPolicyChanged(.usage(.agy))
      if isRunning { pumpMain(until: { gate.hasEntered }, "agy の起動") }
      for reason in reasons { runtime.notifyFallbackPolicyChanged(reason) }
      guard let wait = hub.rootSession.recoveryWait else { return XCTFail("回復待ちが解除されました。") }
      let changes: RecoveryPolicyChangeSet
      if isRunning, let deferred = wait.deferredPolicyChange {
        changes = deferred
      } else if !isRunning, case .policyChange(let pending) = wait.pendingProbe {
        changes = pending
      } else {
        return XCTFail("再確認の契機が失われました。 \(reasons)")
      }
      XCTAssertTrue(changes.evaluates(sonnet.key), "\(reasons)")
      XCTAssertEqual(changes.preservesSuppression(of: sonnet.key), manual, "\(reasons)")
      XCTAssertEqual(changes.hasUsageTrigger, !isRunning || manual, "\(reasons)")
      XCTAssertEqual(wait.excludedFromUsageProbeUntilTimer.contains(sonnet.key), !manual)
      XCTAssertEqual(wait.baselineUsable[sonnet.key], false)
      gate.release()
    }
    XCTAssertEqual(gate.hasEntered, isRunning, "\(reasons)")
  }

  func testPendingClaudeModelChangeSurvivesLaterCodexChanges() throws {
    try assertClaudeModelChangeThenCodexChange(isRunning: false)
  }

  func testDeferredClaudeModelChangeSurvivesLaterCodexChanges() throws {
    try assertClaudeModelChangeThenCodexChange(isRunning: true)
  }

  private func assertClaudeModelChangeThenCodexChange(isRunning: Bool) throws {
    let laterChanges: [HarnessFallbackPolicyChangeReason] = [
      .adapterConfiguration([.codex]), .usage(.codex, isManual: true),
    ]
    let candidate = Support.fake(.claude, "default")
    for later in laterChanges {
      let gate = AsyncGate()
      try assertRecoveryAfterClaudeSuppression(failingAgy: gate) { runtime, hub, world in
        world.recover(.claude)
        if isRunning {
          world.chain.append(Support.fake(.agy))
          runtime.notifyFallbackPolicyChanged(.usage(.agy))
          pumpMain(until: { gate.hasEntered }, "agy の起動")
        }
        runtime.notifyFallbackPolicyChanged(.modelOptions(.claude))
        runtime.notifyFallbackPolicyChanged(later)
        guard let wait = hub.rootSession.recoveryWait else { return XCTFail("回復待ちが解除されました。") }
        let changes: RecoveryPolicyChangeSet
        if isRunning, let deferred = wait.deferredPolicyChange {
          changes = deferred
        } else if !isRunning, case .policyChange(let pending) = wait.pendingProbe {
          changes = pending
        } else {
          return XCTFail("再確認の契機が失われました。")
        }
        XCTAssertEqual(wait.excludedFromUsageProbeUntilTimer, [candidate.key])
        XCTAssertFalse(changes.preservesSuppression(of: candidate.key))
        XCTAssertTrue(
          changes.preservesSuppression(of: Support.fake(.claude, "claude-sonnet-4-6").key))
        XCTAssertTrue(changes.evaluates(Support.fake(.codex).key))
        gate.release()
      }
    }
  }

  func testSettingsIncludeClaudeDefaultSuppressionBypassInEitherOrder() {
    let settings = RecoveryPolicyChangeSet(.settings)
    let models = RecoveryPolicyChangeSet(.modelOptions(.claude))
    var first = settings
    first.formUnion(models)
    var second = models
    second.formUnion(settings)
    XCTAssertEqual(first, settings)
    XCTAssertEqual(second, settings)
  }

  func testClaudeModelChangeKeepsCodexBaselineUntilUsageArrives() throws {
    let codex = Support.fake(.codex)
    let (hub, world) = try startHub(
      kind: .agy, chain: [Support.fake(.claude, "default"), codex])
    defer { Support.shutdown(hub) }
    enterWaitWithExhaustedQuotas(hub, world)
    world.recover(.codex)
    hub.handleFallbackPolicyChange(.modelOptions(.claude))
    XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
    XCTAssertEqual(hub.rootSession.recoveryWait?.baselineUsable[codex.key], false)
    hub.handleFallbackPolicyChange(.usage(.codex))
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "Codex の回復確認")
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func testOnlyChangesIncludingUsageSuppressRepeatedAutomaticProbes() throws {
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let candidate = Support.fake(.claude, "default")
    var launches = 0
    let (hub, world) = try startHub(
      kind: .codex, chain: [candidate],
      launcher: { kind in
        guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
        launches += 1
        return HarnessAdapterCommand(executable: script, arguments: ["Opus 4.6", reset, "100"])
      })
    defer { Support.shutdown(hub) }
    installRegistryWorld(world, on: hub, registry: HarnessHubRegistry())
    world.exhaust(.codex)
    world.exhaust(.claude)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "回復待ちへの移行")
    let batches: [[HarnessFallbackPolicyChangeReason]] = [
      [.settings], [.config(.reservedPools)], [.usage(.claude), .modelOptions(.claude)],
    ]
    for (index, batch) in batches.enumerated() {
      world.recover(.claude)
      for change in batch { hub.handleFallbackPolicyChange(change) }
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "未回復の確認")
      XCTAssertEqual(launches, index + 1)
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer,
        batch.contains(.usage(.claude)) ? [candidate.key] : [])
    }
    world.recover(.claude)
    hub.handleFallbackPolicyChange(.usage(.claude))
    XCTAssertNil(hub.rootSession.recoveryWait?.pendingProbe)
    XCTAssertEqual(hub.rootSession.recoveryWait?.baselineUsable[candidate.key], false)
    XCTAssertEqual(world.pendingTimers.count, 1)
  }
}
