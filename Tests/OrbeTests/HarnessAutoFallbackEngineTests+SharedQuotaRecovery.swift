import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func openLiveSonnet(
    in runtime: HarnessRuntime, script: String, exhausted: Bool = false
  ) throws {
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let other = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .claude, model: "default",
          launcher: { _ in
            HarnessAdapterCommand(
              executable: script,
              arguments: ["Sonnet 4.6", reset, exhausted ? "100" : "10", "", "sonnet"])
          }))
    }
    Support.awaitMainVoid { await runtime.usageStore.refresh(kinds: [.claude]).value }
    XCTAssertEqual(runtime.usageStore.quota(for: .claude).state, .loaded)
    XCTAssertTrue(runtime.usageStore.liveQuotaConnection(.claude) === other.rootSession.connection)
    XCTAssertEqual(
      runtime.hubRegistry.liveModelChoice(for: .claude), claudeDefaultChoice("Sonnet 4.6"))
  }

  func deliveredCodexWait(
    in runtime: HarnessRuntime,
    launchClaude: @escaping @MainActor () async throws -> HarnessAdapterCommand
  ) throws -> (HarnessHub, HarnessFallbackWorld) {
    publishExhaustion("plan", in: runtime)
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            if kind == .claude { return try await launchClaude() }
            return try await Support.fakeLauncher()(kind)
          }))
    }
    let world = installSharedQuota(on: hub, in: runtime, useRuntimeServices: true)
    hub.submitHuman("!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "配信済みの親の回復待ち")
    XCTAssertNotNil(hub.rootSession.recoveryWait?.inProgressTurn)
    world.exhaust(.codex)
    return (hub, world)
  }

  func testLiveSonnetDoesNotBypassReservedOpusOnNewClaudeConnection() throws {
    for behavior in ["fetched", "no-quota", "unsupported"] {
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      let registry = runtime.hubRegistry
      defer {
        Support.shutdownAll(registry)
        runtime.finalizeForTermination()
      }
      runtime.usageStore.now = { HarnessFallbackFixtures.now }
      let script = try makeClaudeDefaultQuotaScript()
      let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
      try openLiveSonnet(in: runtime, script: script)
      let (hub, world) = try deliveredCodexWait(in: runtime) {
        HarnessAdapterCommand(
          executable: script, arguments: ["Opus 4.6", reset, "10", "", behavior])
      }
      world.reserved = [
        HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus"),
        HarnessQuotaPoolKey(kind: .codex, poolId: HarnessQuotaPool.codexBasePoolId),
      ]
      Support.awaitMainVoid { await runtime.usageStore.refresh(kinds: [.claude]).value }
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertEqual(hub.rootSession.kind, .codex, behavior)
      XCTAssertTrue(Probe.handoffs(hub).isEmpty, behavior)
      XCTAssertEqual(
        hub.rootExhaustedStopBanner?.candidates.map(\.reason), [.poolReserved, .poolReserved],
        behavior)
      XCTAssertEqual(hub.verifiedModelChoice(for: .claude), claudeDefaultChoice("Opus 4.6"))
      let ids = runtime.usageStore.quota(for: .claude).pools.map(\.id)
      XCTAssertEqual(ids, ["plan", behavior == "fetched" ? "seven_day_opus" : "seven_day_sonnet"])
    }
  }

  func testLiveSonnetDoesNotBypassCancellationOfStaleClaudeLaunch() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let launch = AsyncGate()
    defer {
      launch.release()
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    try openLiveSonnet(in: runtime, script: script)
    var attempts = 0
    let (hub, _) = try deliveredCodexWait(in: runtime) {
      attempts += 1
      if attempts == 1 { _ = await launch.wait(resumeOnCancel: false) }
      let name = attempts == 1 ? "Opus 4.6" : "Haiku 4.5"
      return HarnessAdapterCommand(executable: script, arguments: [name, reset, "10"])
    }
    runtime.usageStore.refresh(kinds: [.claude])
    pumpMain(until: { launch.hasEntered }, "別会話の利用枠更新後の Claude 起動")
    runtime.notifyFallbackPolicyChanged(.adapterConfiguration([.claude]))
    XCTAssertTrue(launch.wasCancelled)
    launch.release()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.claude])
    XCTAssertEqual(hub.rootSession.currentModelChoice, claudeDefaultChoice("Haiku 4.5"))
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
  }

  func testDeliveredRootRetainsVerifiedOpusUntilReservationReleased() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let (hub, world) = try deliveredCodexWait(in: runtime) {
      HarnessAdapterCommand(executable: script, arguments: ["Opus 4.6", reset, "10"])
    }
    let opus = HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")
    world.reserved = [
      opus, HarnessQuotaPoolKey(kind: .codex, poolId: HarnessQuotaPool.codexBasePoolId),
    ]
    publishExhaustion("seven_day_sonnet", in: runtime)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let banner = try XCTUnwrap(hub.rootExhaustedStopBanner)
    XCTAssertEqual(banner.candidates.map(\.reason), [.poolReserved, .poolReserved])
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    try openLiveSonnet(in: runtime, script: script)
    runtime.notifyFallbackPolicyChanged(.usage(.codex))
    XCTAssertEqual(hub.verifiedModelChoice(for: .claude), claudeDefaultChoice("Opus 4.6"))
    XCTAssertEqual(hub.rootExhaustedStopBanner, banner)
    world.reserved.remove(opus)
    runtime.notifyFallbackPolicyChanged(.config(.reservedPools))
    XCTAssertNil(hub.rootExhaustedStopBanner)
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
  }

  func testManualRefreshResumesAfterOtherConversationUpdatesUsageDuringClose() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let closing = TestScratch.caseDir.appendingPathComponent("closing")
    defer {
      try? FileManager.default.removeItem(at: closing)
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    try openLiveSonnet(in: runtime, script: script, exhausted: true)
    publishExhaustion("plan", in: runtime)
    var launches = 0
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            launches += 1
            let args =
              launches == 1
              ? ["Opus 4.6", reset, "100", closing.path, "hold-close"] : ["Opus 4.6", reset, "10"]
            return HarnessAdapterCommand(executable: script, arguments: args)
          }, processTiming: .init(killGrace: 20, drainGrace: 0.2, exitWaitGrace: 1)))
    }
    let world = installSharedQuota(on: hub, in: runtime)
    world.exhaust(.codex)
    hub.submitHuman("!say 回復後")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "回復待ち")
    publishExhaustion("seven_day_opus", in: runtime)
    pumpMain(until: { FileManager.default.fileExists(atPath: closing.path) }, "未回復の接続の終了待ち")
    Support.awaitMainVoid { await runtime.usageStore.refresh(kinds: [.claude]).value }
    XCTAssertEqual(hub.rootSession.closingConnections.count, 1)
    XCTAssertEqual(
      runtime.usageStore.quota(for: .claude).pools.map(\.id), ["plan", "seven_day_sonnet"])
    try FileManager.default.removeItem(at: closing)
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "割り込み後の再予約")
    let candidate = Support.fake(.claude, "default")
    let wait = try XCTUnwrap(hub.rootSession.recoveryWait)
    XCTAssertEqual(wait.baselineUsable[candidate.key], false)
    XCTAssertFalse(wait.excludedUntilTimer.contains(candidate.key))
    XCTAssertEqual(wait.excludedFromUsageProbeUntilTimer, [candidate.key])
    let recovery = world.now.addingTimeInterval(900)
    XCTAssertEqual(
      wait.detail.candidates.first?.reason,
      .quotaExhausted(poolLabel: "Opus 7d", resetAtMs: recovery.millisSince1970))
    XCTAssertEqual(wait.earliestRecoveryAt, recovery)
    XCTAssertEqual(wait.nextProbeAt, recovery.addingTimeInterval(5))
    XCTAssertEqual(world.pendingTimers.map(\.fireAt), [recovery.addingTimeInterval(5)])
    Support.awaitMainVoid {
      await runtime.usageStore.refresh(kinds: [.claude], isManual: true).value
    }
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(launches, 2)
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }
}
