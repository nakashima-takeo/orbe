import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testInterruptedClaudeVerificationStopsAfterCodexSwitchFailure() throws {
    let request = TestScratch.caseDir.appendingPathComponent("interrupted-quota")
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    var attempts: [HarnessAgentKind] = []
    let codex = Support.fake(.codex, "m1")
    let (hub, world) = try startHub(
      kind: .agy, chain: [codex, Support.fake(.claude, "default")],
      launcher: { kind in
        if kind == .agy { return try await Support.fakeLauncher()(kind) }
        attempts.append(kind)
        guard kind == .claude else { throw HarnessAdapterError.adapterNotInstalled(kind) }
        return HarnessAdapterCommand(
          executable: script, arguments: ["Opus 4.6", reset, "10", request.path])
      })
    defer {
      try? FileManager.default.removeItem(at: request)
      Support.shutdown(hub)
    }
    enterWaitWithExhaustedQuotas(hub, world)
    let previous = try XCTUnwrap(hub.rootSession.recoveryWait?.detail)
    XCTAssertEqual(
      previous.candidates.map(\.reason.resetAtMs),
      Array(repeating: world.now.addingTimeInterval(3_600).millisSince1970, count: 2))
    world.recover(.codex)
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(until: { FileManager.default.fileExists(atPath: request.path) }, "Claude の利用枠取得")
    guard case .switchFailed(let error) = hub.rootSession.fallbackCycle.failureReasons[codex.key]
    else {
      return XCTFail("Codex の切替失敗が記録されていません。")
    }
    world.availableAdapters = [.codex, .agy]
    hub.handleFallbackPolicyChange(.adapterConfiguration([.claude]))
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "構成変更後の停止判定")
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    XCTAssertEqual(attempts, [.codex, .claude])
    let detail = try XCTUnwrap(hub.rootExhaustedStopBanner)
    XCTAssertEqual(
      detail.candidates.map(\.reason), [.switchFailed(detail: error), .adapterUnavailable])
    XCTAssertNil(detail.earliestRecoveryAt)
    XCTAssertEqual(Probe.exhaustedLogs(hub).last?.mode, .stopped)
  }

  func testInterruptedCodexProbeKeepsSuppressedClaudeEligibleForManualRefresh() throws {
    try assertClaudeRecoveryAfterCodexInterruption(trigger: .usage(.claude, isManual: true))
  }

  func testInterruptedCodexProbeKeepsSuppressedClaudeEligibleForSettings() throws {
    try assertClaudeRecoveryAfterCodexInterruption(trigger: .settings)
  }

  func testInterruptedTimerRechecksUnconfirmedClaudeWithoutExcludingIt() throws {
    try assertClaudeRecoveryAfterCodexInterruption(trigger: nil)
  }

  private func assertClaudeRecoveryAfterCodexInterruption(
    trigger: HarnessFallbackPolicyChangeReason?
  ) throws {
    let launch = AsyncGate()
    let candidate = Support.fake(.claude, "default")
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    var attempts: [HarnessAgentKind] = []
    let (hub, world) = try startHub(
      kind: .agy, chain: [candidate, Support.fake(.codex)],
      launcher: { kind in
        if kind == .agy { return try await Support.fakeLauncher()(kind) }
        attempts.append(kind)
        if kind == .codex {
          _ = await launch.wait()
          throw HarnessAdapterError.adapterNotInstalled(kind)
        }
        return HarnessAdapterCommand(
          executable: script, arguments: ["Opus 4.6", reset, attempts.count == 1 ? "100" : "10"])
      })
    defer {
      launch.release()
      Support.shutdown(hub)
    }
    installRegistryWorld(world, on: hub, registry: HarnessHubRegistry())
    enterWaitWithExhaustedQuotas(hub, world)
    world.recover(.claude)
    if trigger != nil {
      hub.handleFallbackPolicyChange(.usage(.claude))
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "Claude の未回復確認")
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.excludedFromUsageProbeUntilTimer, [candidate.key])
      world.recover(.claude)
      world.recover(.codex)
      hub.handleFallbackPolicyChange(.usage(.codex))
    } else {
      world.recover(.codex)
      world.fireLatestTimer()
    }
    pumpMain(until: { launch.hasEntered }, "Codex の起動")
    if trigger == nil {
      XCTAssertEqual(
        hub.rootSession.fallbackCycle.failureReasons[candidate.key]?.isRecoverableQuota, true)
      world.recover(.claude)
    }
    world.availableAdapters = [.claude, .agy]
    hub.handleFallbackPolicyChange(.adapterConfiguration([.codex]))
    launch.release()
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "Codex の構成変更後の再判定")
    if let trigger {
      let wait = try XCTUnwrap(hub.rootSession.recoveryWait)
      XCTAssertEqual(wait.baselineUsable[candidate.key], false)
      XCTAssertEqual(wait.excludedFromUsageProbeUntilTimer, [candidate.key])
      XCTAssertFalse(wait.excludedUntilTimer.contains(candidate.key))
      XCTAssertEqual(world.pendingTimers.count, 1)
      hub.handleFallbackPolicyChange(trigger)
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "Claude の再確認")
    }
    XCTAssertEqual(attempts, [.claude, .codex, .claude])
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.claude])
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func enterWaitWithExhaustedQuotas(_ hub: HarnessHub, _ world: HarnessFallbackWorld) {
    hub.submitHuman("!say 初回")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    for kind in HarnessAgentKind.allCases { world.exhaust(kind) }
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "全候補の回復待ち")
  }
}
