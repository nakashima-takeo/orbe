import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private enum SecondIterationChange {
    case reserved
    case datedLimit
    case recovered
  }

  func testUnidentifiedProbeSecondIterationReflectsStateAndTargetChanges() throws {
    for change in [SecondIterationChange.reserved, .datedLimit, .recovered] {
      try checkSecondIterationAgyStateChange(change)
    }
    try checkSecondIterationAgyTargetChange()
  }

  private func checkSecondIterationAgyStateChange(_ change: SecondIterationChange) throws {
    let agyLog = HarnessPromptLog(name: "iter2-\(change)")
    let gate = try CommandGate("iter2-\(change)-\(UUID().uuidString)")
    let heldCodex = TestScratch.caseDir.appendingPathComponent("iter2-codex-\(UUID().uuidString)")
    try ExtensionCatalogFixture.executable(at: heldCodex, gate.wait + "\nexit 1\n")
    let agyCmd = unprobeable(
      agyLog, extra: ["--add-model", "gemini-pro", "--add-model", "gemini-flash"])
    let runtime = try runtimeForLimit(agyCmd)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    layer[SettingKeys.harnessAdapterCommandCodex] = "'\(heldCodex.path)'"
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    defer {
      try? gate.open()
      try? runtime.configStore.setPoolReserved(false, kind: .agy, poolId: "gemini-pro")
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.codex), Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    world.installTimer(on: hub)
    let adapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)
    try seedMultiGeminiAndEnterUnidentifiedWait(
      on: runtime, hub: hub, adapter: adapter, world: world)

    world.now += 65
    world.fireLatestTimer()
    pumpMain(until: { hub.isParentHandoffInProgress })
    try applySecondIterationChange(change, runtime: runtime, adapter: adapter, world: world)
    try gate.open()
    try assertSecondIterationOutcome(change, hub: hub, world: world, agyLog: agyLog)
  }

  private func seedMultiGeminiAndEnterUnidentifiedWait(
    on runtime: HarnessRuntime, hub: HarnessHub, adapter: HarnessAdapterCommand,
    world: HarnessFallbackWorld
  ) throws {
    let multiRaw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#
    let multiStatus = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(
        try XCTUnwrap(HarnessJSONValue.parse(line: Data(multiRaw.utf8)))))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: multiStatus, agyAdapterCommand: adapter))
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-small", sessionModelHints: nil,
        detail: .init(
          poolId: "codex", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError)))
    let resetText = ISO8601DateFormatter().string(from: world.now + 300)
    hub.submitHuman(
      "!say 途中\n!prompt-error-on agy/gemini-pro -32003 {\"resetsAt\":\"\(resetText)\"}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
  }

  private func applySecondIterationChange(
    _ change: SecondIterationChange, runtime: HarnessRuntime,
    adapter: HarnessAdapterCommand, world: HarnessFallbackWorld
  ) throws {
    switch change {
    case .reserved:
      try runtime.configStore.setPoolReserved(true, kind: .agy, poolId: "gemini-pro")
    case .datedLimit:
      runtime.usageStore.handleSignal(
        .quotaExceeded(
          kind: .agy, model: "gemini-pro", sessionModelHints: nil,
          detail: .init(
            poolId: "gemini-pro", meterId: "primary", resetsAt: world.now + 120, rateLimit: nil,
            source: .acpError),
          agyAdapterCommand: adapter))
    case .recovered:
      world.now += 300
    }
  }

  private func assertSecondIterationOutcome(
    _ change: SecondIterationChange, hub: HarnessHub,
    world: HarnessFallbackWorld, agyLog: HarnessPromptLog
  ) throws {
    switch change {
    case .reserved:
      Support.waitForOutcomes(in: hub, atLeast: 1)
      guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
        return XCTFail("温存変化後は回復待ちを続けず即停止するべき")
      }
      XCTAssertEqual(detail.candidates.last?.reason, .poolReserved)
    case .datedLimit:
      pumpMain(until: {
        world.timers.count == 2 && hub.rootSession.recoveryWait?.isProbing == false
      })
      XCTAssertEqual(world.pendingTimers.first?.fireAt, world.now + 125)
    case .recovered:
      Support.waitForOutcomes(in: hub, atLeast: 1)
      guard case .completed = Probe.outcomes(hub).last else {
        return XCTFail("回復完了した agy 候補が 2 周目で選ばれるべき: \(Probe.outcomes(hub))")
      }
      XCTAssertEqual(agyLog.models, ["gemini-pro", "gemini-pro"])
    }
  }

  private func checkSecondIterationAgyTargetChange() throws {
    let agyLogA = HarnessPromptLog(name: "iter2-target-a")
    let agyLogB = HarnessPromptLog(name: "iter2-target-b")
    let gate = try CommandGate("iter2-target-\(UUID().uuidString)")
    let heldClaude = TestScratch.caseDir.appendingPathComponent("iter2-claude-\(UUID().uuidString)")
    try ExtensionCatalogFixture.executable(at: heldClaude, gate.wait + "\nexit 1\n")
    let agyCmdA = unprobeable(agyLogA, extra: ["--add-model", "gemini-pro"])
    let agyCmdB = unprobeable(
      agyLogB, extra: ["--add-model", "gemini-pro", "--add-model", "extra"])
    var currentAgyCmd = agyCmdA
    let runtime = try runtimeForLimit(agyCmdA)
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = currentAgyCmd
      layer[SettingKeys.harnessAdapterCommandClaude] = "'\(heldClaude.path)'"
      layer[SettingKeys.harnessAdapterCommandCodex] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
      return EffectiveSettings(layer)
    }
    defer {
      try? gate.open()
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.claude), Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let workspace = UUID()
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: workspace, kind: .codex, model: "fake-small",
          launcher: runtime.makeAdapterLauncher {
            runtime.effectiveSettingsForWorkspace(workspace)
          }))
    }
    world.installTimer(on: hub)
    let adapterA = try runtime.adapterResolver.resolveCommand(
      for: .agy, settings: runtime.effectiveSettingsForWorkspace(hub.workspaceId)
    ).inDirectory(hub.cwd)
    installTargetChangeRecoveryWait(on: hub, adapter: adapterA, now: world.now)

    world.now += 65
    world.fireLatestTimer()
    pumpMain(until: { hub.isParentHandoffInProgress })
    currentAgyCmd = agyCmdB
    try gate.open()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("2 周目で新実行先の agy が選ばれるべき: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(agyLogA.texts.count, 0)
    XCTAssertEqual(agyLogB.texts.count, 1)
  }

  private func installTargetChangeRecoveryWait(
    on hub: HarnessHub, adapter: HarnessAdapterCommand, now: Date
  ) {
    var budget = ActiveTurnBudget(
      originalDeliveries: [HarnessMessages.humanMessage("!say 新実行先へ")],
      turnStartCommittedCount: 0, startedAt: now, startedUptime: 0, hasProgress: false)
    budget.unidentifiedLimits[.init(adapter: adapter.target, model: "gemini-pro")] = .until(
      now + 300)
    hub.rootSession.recoveryWait = HarnessSessionRecoveryWait(
      generation: 1, agyResumeTarget: nil, inProgressTurn: budget,
      reason: .init(
        trigger: .quotaExhausted, poolLabel: nil, thresholdPercent: nil, resetAtMs: nil),
      detail: .init(candidates: [
        .init(
          kind: .claude, model: "fake-small",
          reason: .quotaExhausted(poolLabel: nil, resetAtMs: (now + 60).millisSince1970)),
        .init(
          kind: .agy, model: "gemini-pro",
          reason: .quotaExhausted(poolLabel: nil, resetAtMs: (now + 300).millisSince1970)),
      ]),
      nextProbeAt: now + 65, needsWaitingEntry: false,
      baselineUsable: [:], excludedUntilTimer: [])
    hub.scheduleRecoveryTimer(hub.rootSession)
  }
}
