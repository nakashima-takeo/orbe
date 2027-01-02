import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testEmptyingPrioritiesMidFallbackClearsCycleSoManualRetryWorks() throws {
    let agyLog = HarnessPromptLog(name: "clear-cycle-retry")
    let gate = try CommandGate()
    let heldCodex = TestScratch.caseDir.appendingPathComponent("held-codex-\(UUID().uuidString)")
    try ExtensionCatalogFixture.executable(at: heldCodex, gate.wait + "\nexit 1\n")
    let agyCmd = unprobeable(agyLog, extra: ["--add-model", "gemini-pro"])
    let runtime = try runtimeForLimit(agyCmd)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    layer[SettingKeys.harnessAdapterCommandCodex] = "'\(heldCodex.path)'"
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    defer {
      try? gate.open()
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    let adapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    hub.submitHuman("!say 停止入力")
    pumpMain(until: { hub.isParentHandoffInProgress })
    try runtime.configStore.setGlobalFallbackPriority([])
    try gate.open()
    pumpMain(until: { hub.rootExhaustedStopBanner != nil })
    XCTAssertTrue(hub.rootSession.fallbackCycle.triedCandidates.isEmpty)
    XCTAssertTrue(agyLog.texts.isEmpty)

    hub.submitHuman("!say 手動再試行")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(agyLog.texts, ["!say 手動再試行"])
    XCTAssertEqual(
      runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
        forModel: "gemini-pro", hints: .empty
      ).isExhausted ?? false,
      false)
  }

  func testRecoveryProbeEmptyingPrioritiesRespectsDeferredPolicyChange() throws {
    let agyLog = HarnessPromptLog(name: "probe-deferred-agy")
    let claudeLog = HarnessPromptLog(name: "probe-deferred-claude")
    let gate = try CommandGate("probe-deferred-\(UUID().uuidString)")
    let heldCodex = TestScratch.caseDir.appendingPathComponent("probe-codex-\(UUID().uuidString)")
    try ExtensionCatalogFixture.executable(at: heldCodex, gate.wait + "\nexit 1\n")
    let agyCmd = unprobeable(agyLog, extra: ["--add-model", "gemini-pro"])
    let claudeCmd =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude "
      + claudeLog.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(agyCmd)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    layer[SettingKeys.harnessAdapterCommandCodex] = "'\(heldCodex.path)'"
    layer[SettingKeys.harnessAdapterCommandClaude] = claudeCmd
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    defer {
      try? gate.open()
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
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-small", sessionModelHints: nil,
        detail: .init(
          poolId: "codex", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError)))
    hub.submitHuman(
      #"!say 途中\#n!prompt-error-on agy/gemini-pro -32003 {"poolId":"gemini"}"#)
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })

    installDeferredPriorityRestore(on: hub, runtime: runtime, next: [Support.fake(.claude)])
    world.now += 65
    world.fireLatestTimer()
    pumpMain(until: { hub.isParentHandoffInProgress })
    try runtime.configStore.setGlobalFallbackPriority([])
    try gate.open()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("deferredPolicyChange の再評価で claude へ切り替えて完了するべき: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .claude)
    XCTAssertEqual(claudeLog.texts.count, 1)
  }

  private func installDeferredPriorityRestore(
    on hub: HarnessHub, runtime: HarnessRuntime, next: [HarnessFallbackCandidate]
  ) {
    let baseProvider = hub.fallbackLaunchContextProvider
    var emptyObservedDuringProbe = false
    hub.fallbackLaunchContextProvider = { [weak hub] in
      if emptyObservedDuringProbe, hub?.rootSession.recoveryWait?.isProbing == false {
        try? runtime.configStore.setGlobalFallbackPriority(next)
        emptyObservedDuringProbe = false
      }
      let launch = baseProvider?()
      if launch?.config.globalFallbackPriority.isEmpty == true,
        hub?.rootSession.recoveryWait?.isProbing == true
      {
        emptyObservedDuringProbe = true
      }
      return launch
    }
  }

  func testQueueHumanRejectsModelSwitchDuringRecoveryWaitOrInquiryAndPreservesExplicitRetry() throws
  {
    try checkQueueHumanDuringRecoveryWait()
    try checkQueueHumanDuringActiveChildAndInquiry()
  }

  private func checkQueueHumanDuringRecoveryWait() throws {
    let agyLog = HarnessPromptLog(name: "queue-wait-model")
    let runtime = try runtimeForLimit(
      unprobeable(agyLog, extra: ["--add-model", "gemini-pro", "--add-model", "claude-sonnet-4"]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    world.installTimer(on: hub)
    let adapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError),
        agyAdapterCommand: adapter))
    hub.submitHuman("!say 回復待ち")
    pumpMain(until: {
      Probe.isWaitingRecovery(hub) && hub.rootSession.recoveryWait?.isProbing == false
    })

    XCTAssertFalse(hub.queueHuman("/model claude-sonnet-4", id: UUID()))
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, "gemini-pro")
  }

  private func checkQueueHumanDuringActiveChildAndInquiry() throws {
    let agyLog = HarnessPromptLog(name: "queue-child-agy")
    let codexLog = HarnessPromptLog(name: "queue-child-codex")
    let childGate = TestScratch.caseDir.appendingPathComponent("child-work-\(UUID().uuidString)")
    let agyCmd = unprobeable(agyLog, extra: ["--add-model", "gemini-pro"])
    let codexCmd =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex "
      + codexLog.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(agyCmd)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    layer[SettingKeys.harnessAdapterCommandCodex] = codexCmd
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    defer {
      try? Data().write(to: childGate)
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    let adapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)
    hub.submitHuman(
      try Support.toolLine(
        "Agent",
        ["cli": "codex", "prompt": "!permission child\n!await-file \(childGate.path)\n!say 完了"]))
    pumpMain(until: { !hub.inquiries.isEmpty && hub.rootSession.turn == nil })
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    XCTAssertEqual(try Support.awaitMain { await hub.confirmCurrentModel() }, .changed)
    XCTAssertEqual(hub.pendingAgyRetry?.source, .explicitSelection)
    XCTAssertFalse(hub.queueHuman("/model claude-sonnet-4", id: UUID()))

    XCTAssertTrue(hub.queueHuman("!say 問い合わせ中の予約", id: UUID()))
    pumpMain(until: { hub.rootExhaustedStopBanner != nil })
    XCTAssertEqual(agyLog.texts.count, 1)
    XCTAssertEqual(hub.pendingAgyRetry?.source, .explicitSelection)
    hub.dismissRootExhaustedStopBanner()

    let inquiry = try XCTUnwrap(hub.inquiries.first)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    pumpMain(until: { hub.inquiries.isEmpty && hub.hasActiveOrWaitingWork })
    XCTAssertTrue(hub.queueHuman("!say 子稼働中の予約", id: UUID()))
    pumpMain(until: { hub.rootExhaustedStopBanner != nil })
    XCTAssertEqual(agyLog.texts.count, 1)
    XCTAssertEqual(hub.pendingAgyRetry?.source, .explicitSelection)

    try Data().write(to: childGate)
    pumpMain(until: { !hub.hasActiveOrWaitingWork })
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    XCTAssertEqual(hub.pendingAgyRetry?.source, .explicitSelection)

    hub.submitHuman("!say 明示選択の維持再試行")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .agy)
    XCTAssertTrue(agyLog.texts.last?.contains("!say 明示選択の維持再試行") == true)
  }
}
