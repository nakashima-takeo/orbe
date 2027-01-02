import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testManualSwitchDuringInProgressRecoveryWaitRecoversQueuedInputAndKeepsExplicitRetry()
    throws
  {
    let agyLog = HarnessPromptLog(name: "inprog-switch-agy")
    let codexLog = HarnessPromptLog(name: "inprog-switch-codex")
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
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.codex), Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .codex, model: "fake-small",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    world.installTimer(on: hub)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    let reset = ISO8601DateFormatter().string(from: world.now + 60)
    hub.submitHuman(
      "!say 作業中\n!prompt-error -32003 {\"poolId\":\"codex\",\"resetsAt\":\"\(reset)\"}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })

    var recovered: [String] = []
    let observer = hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items.map(\.text) }
    }
    defer { hub.removeObserver(observer) }
    XCTAssertTrue(hub.queueHuman("!say 予約文", id: UUID()))

    let switched = try Support.awaitMain {
      await hub.handoffRoot(to: .agy, model: .explicit("gemini-pro"), origin: .manual)
    }
    XCTAssertEqual(switched, .switched(kind: .agy, model: "gemini-pro"))
    XCTAssertEqual(recovered, ["!say 予約文"])
    XCTAssertTrue(agyLog.texts.isEmpty, "切替直後に予約文が無断自動送信されない")

    hub.submitHuman("!say 明示再試行")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(agyLog.texts, ["!say 明示再試行"])
    let summary = runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
      forModel: "gemini-pro", hints: .empty, at: world.now)
    XCTAssertEqual(summary?.isExhausted ?? false, false)
  }

  func testConfirmCurrentModelAndCLIDefaultSettleRecoveryWaitAndAllowManualRetry() throws {
    for inProgress in [false, true] {
      try checkConfirmCurrentSettlesRecoveryWait(inProgress: inProgress)
    }
    try checkCLIDefaultSettlesUndeliveredRecoveryWait()
  }

  private func checkConfirmCurrentSettlesRecoveryWait(inProgress: Bool) throws {
    let agyLog = HarnessPromptLog(name: "confirm-wait-\(inProgress)")
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", "gemini-pro"]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.codex), Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let settings = runtime.effectiveSettingsForWorkspace(UUID())
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    world.installTimer(on: hub)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-small", sessionModelHints: nil,
        detail: .init(
          poolId: "codex", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError)))
    if inProgress {
      hub.submitHuman(#"!say 途中\#n!prompt-error -32003 {"poolId":"gemini"}"#)
      pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
      XCTAssertTrue(hub.queueHuman("!say 予約", id: UUID()))
    } else {
      runtime.usageStore.handleSignal(
        .quotaExceeded(
          kind: .agy, model: "gemini-pro", sessionModelHints: nil,
          detail: .init(
            poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
          agyAdapterCommand: adapter))
      hub.submitHuman("!say 未配信")
      pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
    }
    var recovered: [String] = []
    let observer = hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items.map(\.text) }
    }
    defer { hub.removeObserver(observer) }

    XCTAssertEqual(try Support.awaitMain { await hub.confirmCurrentModel() }, .changed)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(recovered, [inProgress ? "!say 予約" : "!say 未配信"])
    hub.submitHuman("!say 再試行")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(agyLog.texts.last, "!say 再試行")
    let summary = runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
      forModel: "gemini-pro", hints: .empty, at: world.now)
    XCTAssertEqual(summary?.isExhausted ?? false, false)
  }

  private func checkCLIDefaultSettlesUndeliveredRecoveryWait() throws {
    let agyLog = HarnessPromptLog(name: "clidefault-wait")
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", "gemini-pro"]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.codex), Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let settings = runtime.effectiveSettingsForWorkspace(UUID())
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    world.installTimer(on: hub)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-small", sessionModelHints: nil,
        detail: .init(
          poolId: "codex", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError)))
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    hub.submitHuman("!say 未配信")
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })

    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)), cwd: hub.cwd,
      binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(hub)
    let stream = HarnessStreamModel(body: body)
    let target = HarnessModelPaletteTarget.live(
      stream: stream, hub: hub, runtime: runtime, settings: { settings },
      openAdapterSettings: { _ in })
    guard case .async(let apply) = target.applySelection else { return XCTFail("async でない") }
    let result = try Support.awaitMain {
      await apply(.init(kind: .agy, model: .cliDefault))
    }
    XCTAssertEqual(result, .switched(kind: .agy, model: "gemini-pro"))
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    hub.submitHuman("!say 既定再試行")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(agyLog.texts, ["!say 既定再試行"])
  }

  func testBatchRetryLimitMatchesWhenChildDonePrecedesHumanInputAfterReleaseRecoveryWait() throws {
    let agyLog = HarnessPromptLog(name: "batch-retry")
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", "gemini-pro"]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.codex), Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let settings = runtime.effectiveSettingsForWorkspace(UUID())
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    world.installTimer(on: hub)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-small", sessionModelHints: nil,
        detail: .init(
          poolId: "codex", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError)))
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    XCTAssertEqual(try Support.awaitMain { await hub.confirmCurrentModel() }, .changed)
    hub.rootSession.enqueue(
      delivery: HarnessMessages.childDone(childId: "s2", agent: nil, body: "報告", group: nil),
      answers: nil, startsTurn: true)
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
    XCTAssertEqual(hub.rootSession.inbox.first?.delivery.kind, .childDone)

    hub.submitHuman("!say 手動再試行")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .agy)
    XCTAssertEqual(agyLog.texts.count, 1)
    XCTAssertTrue(agyLog.texts.first?.contains("!say 手動再試行") == true)
    let summary = runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
      forModel: "gemini-pro", hints: .empty, at: world.now)
    XCTAssertEqual(summary?.isExhausted ?? false, false)
  }

  func testEmptyingPrioritiesStopsManualRetryRequiredAgyInPreTurnAndContinuation() throws {
    try checkEmptyPriorityStopsPreTurnManualRetry()
    try checkEmptyPriorityStopsContinuationManualRetry()
    try checkEmptyPriorityStopsPendingContinuationManualRetry()
  }

  private func checkEmptyPriorityStopsPreTurnManualRetry() throws {
    let agyLog = HarnessPromptLog(name: "empty-preturn")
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
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    hub.submitHuman("!say 送信しない")
    pumpMain(until: { hub.isParentHandoffInProgress }, "フォールバック切替中")
    try runtime.configStore.setGlobalFallbackPriority([])
    try gate.open()
    pumpMain(until: { hub.rootExhaustedStopBanner != nil || !agyLog.texts.isEmpty })
    XCTAssertEqual(
      hub.rootExhaustedStopBanner?.candidates.map(\.reason), [.manualRetryRequired])
    XCTAssertTrue(agyLog.texts.isEmpty)
  }

  private func checkEmptyPriorityStopsContinuationManualRetry() throws {
    let agyLog = HarnessPromptLog(name: "empty-cont")
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", "gemini-pro"]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), kind: .codex)
    let adapter = try runtime.adapterResolver.resolveCommand(
      for: .agy, settings: runtime.effectiveSettingsForWorkspace(hub.workspaceId)
    ).inDirectory(hub.cwd)
    var didHold = false
    let observer = hub.addObserver { [weak hub] event in
      guard case .sessionsChanged = event, !didHold, let hub,
        hub.rootSession.kind == .agy
      else { return }
      didHold = true
      runtime.usageStore.handleSignal(
        .quotaExceeded(
          kind: .agy, model: "gemini-pro", sessionModelHints: nil,
          detail: .init(
            poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
          agyAdapterCommand: adapter))
      hub.approvalPolicySwitchTarget = .auto
    }
    defer { hub.removeObserver(observer) }
    hub.submitHuman("!prompt-error-on codex/fake-small -32003 {}\n!say 送信しない")
    pumpMain(until: { !hub.approvalPolicySwitchWaiters.isEmpty })
    try runtime.configStore.setGlobalFallbackPriority([])
    hub.approvalPolicySwitchTarget = nil
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
      return XCTFail("手動再試行必須の agy は自動送信せず停止するべき: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(detail.candidates.map(\.reason), [.manualRetryRequired])
    XCTAssertTrue(agyLog.texts.isEmpty)
  }

  private func checkEmptyPriorityStopsPendingContinuationManualRetry() throws {
    let agyLog = HarnessPromptLog(name: "empty-pending-cont")
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", "gemini-pro"]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([])
    let settings = runtime.effectiveSettingsForWorkspace(UUID())
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    let budget = ActiveTurnBudget(
      originalDeliveries: [HarnessMessages.humanMessage("!say 送信しない")],
      turnStartCommittedCount: 0, startedAt: Date(), startedUptime: 0, hasProgress: false)
    hub.rootSession.pendingTurnContinuation = (budget, .recovered)
    XCTAssertTrue(hub.holdContinuationIfUnavailable(hub.rootSession))
    XCTAssertNil(hub.rootSession.pendingTurnContinuation)
    guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
      return XCTFail("pendingTurnContinuation も手動再試行必須なら停止するべき")
    }
    XCTAssertEqual(detail.candidates.map(\.reason), [.manualRetryRequired])
    XCTAssertTrue(agyLog.texts.isEmpty)
  }
}
