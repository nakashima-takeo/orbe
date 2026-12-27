import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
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
