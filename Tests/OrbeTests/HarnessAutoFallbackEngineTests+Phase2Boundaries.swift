import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testHandoffInitialQuotaSignalsRunAfterModelUpdateWithoutClearingStopBanner() throws {
    let status =
      #"{"pools":["#
      + #"{"poolId":"gemini","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
      + #"{"poolId":"3p","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#
    let agyCmd = unprobeable(
      HarnessPromptLog(name: "handoff-init-quota"),
      extra: ["--add-model", "gemini-pro", "--initial-quota", "--quota-json", status])
    let runtime = try runtimeForLimit(agyCmd)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    layer[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex --add-model o3"
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .codex, model: "o3",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    hub.showRootExhaustedStopBanner(
      .init(candidates: [.init(kind: .agy, model: "gemini-pro", reason: .manualRetryRequired)]))

    var modelAtInitialQuota: String?
    var replacingAtInitialQuota: Bool?
    let baseHandler = runtime.hubRegistry.onUsageSignal
    runtime.hubRegistry.setUsageSignalHandler { [weak hub] signal in
      if case .quotaStatusUpdated(.agy, _, _) = signal {
        modelAtInitialQuota = hub?.rootSession.currentModel
        replacingAtInitialQuota = hub?.rootSession.isReplacingConnection
      }
      baseHandler?(signal)
      return nil
    }
    let switched = try Support.awaitMain {
      await hub.handoffRoot(to: .agy, model: .explicit("gemini-pro"), origin: .automatic)
    }
    XCTAssertEqual(switched, .switched(kind: .agy, model: "gemini-pro"))
    XCTAssertEqual(modelAtInitialQuota, "gemini-pro")
    XCTAssertEqual(replacingAtInitialQuota, false)
    XCTAssertNotNil(hub.rootExhaustedStopBanner, "旧モデル o3 の 3p 判定で停止バナーを誤消去しない")
  }

  func testWaitingRecoveryEntryIsRecordedWhenGateOrPausedResumeCommitsTimerWait() throws {
    let agyLog = HarnessPromptLog(name: "waiting-entry-gate")
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", "gemini-pro"]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, "gemini-pro")]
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
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: world.now + 120, rateLimit: nil,
          source: .acpError),
        agyAdapterCommand: adapter))
    let budget = ActiveTurnBudget(
      originalDeliveries: [HarnessMessages.humanMessage("!say 継続")],
      turnStartCommittedCount: 0, startedAt: world.now, startedUptime: 0, hasProgress: false)

    func waitingEntries() -> Int {
      hub.entries(forSession: "s1").filter {
        if case .fallbackExhausted(let entry) = $0 { return entry.mode == .waitingRecovery }
        return false
      }.count
    }

    hub.rootSession.recoveryWait = HarnessSessionRecoveryWait(
      generation: 1, agyResumeTarget: nil, inProgressTurn: budget,
      reason: .init(
        trigger: .quotaExhausted, poolLabel: nil, thresholdPercent: nil, resetAtMs: nil),
      detail: .init(candidates: [
        .init(
          kind: .agy, model: "gemini-pro",
          reason: .quotaExhausted(poolLabel: nil, resetAtMs: (world.now + 120).millisSince1970))
      ]),
      nextProbeAt: world.now + 125, needsWaitingEntry: true,
      baselineUsable: [:], excludedUntilTimer: [])
    hub.gateRecoveryWait(hub.rootSession, changes: .init(.settings))
    XCTAssertEqual(waitingEntries(), 1, "gateRecoveryWait の待機確定で履歴を記録する")

    hub.rootSession.recoveryWait?.needsWaitingEntry = true
    hub.pauseRecoveryWaitForManualSwitch(hub.rootSession)
    hub.resumePausedRecoveryWait(hub.rootSession)
    XCTAssertEqual(waitingEntries(), 2, "resumePausedRecoveryWait の待機確定で履歴を記録する")
  }

  func testDeliveredTurnExhaustedStopRecoversQueuedInputsWithoutAutoSendOrDuplicateStop() throws {
    try checkDeliveredStopRecoversQueued(
      model: "unknown-model", detail: "{}", viaRecoveryWait: false)
    try checkDeliveredStopRecoversQueued(
      model: "gemini-pro", detail: #"{"poolId":"gemini","meterId":"primary"}"#,
      viaRecoveryWait: true)
  }

  private func checkDeliveredStopRecoversQueued(
    model: String, detail: String, viaRecoveryWait: Bool
  ) throws {
    let gate = TestScratch.caseDir.appendingPathComponent("deliv-stop-\(UUID().uuidString)")
    let agyLog = HarnessPromptLog(name: "deliv-stop-\(viaRecoveryWait)-\(detail.count)")
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", model]))
    defer {
      try? Data().write(to: gate)
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, model)]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let settings = runtime.effectiveSettingsForWorkspace(UUID())
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: model,
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    world.installTimer(on: hub)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    var recovered: [String] = []
    let observer = hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items.map(\.text) }
    }
    defer { hub.removeObserver(observer) }

    hub.submitHuman("!await-file \(gate.path)\n!prompt-error -32003 \(detail)")
    pumpMain(until: { agyLog.texts.count == 1 }, "初回送信の開始")
    if viaRecoveryWait {
      runtime.usageStore.handleSignal(
        .quotaExceeded(
          kind: .agy, model: model, sessionModelHints: nil,
          detail: .init(
            poolId: "gemini", meterId: "secondary", resetsAt: world.now + 60, rateLimit: nil,
            source: .acpError),
          agyAdapterCommand: adapter))
    }
    XCTAssertTrue(hub.queueHuman("!say 予約入力", id: UUID()))
    try Data().write(to: gate)
    if viaRecoveryWait {
      pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
      world.now += 65
      world.fireLatestTimer()
    }
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(recovered, ["!say 予約入力"])
    XCTAssertEqual(agyLog.texts.count, 1, "停止直後に予約入力が枯渇先へ自動送信されない")
    XCTAssertEqual(Probe.outcomes(hub).count, 1)
    let stoppedEntries = hub.entries(forSession: "s1").filter {
      if case .fallbackExhausted(let entry) = $0 { return entry.mode == .stopped }
      return false
    }
    XCTAssertTrue(stoppedEntries.isEmpty, "二重停止履歴を作らない")
  }

  func testUnidentifiedAgyLimitIsPreservedEvenWhenStoreAlreadyHasAnotherExhaustedPool() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("unid-other-\(UUID().uuidString)")
    let agyLog = HarnessPromptLog(name: "unid-other-pool")
    let runtime = try runtimeForLimit(
      unprobeable(agyLog, extra: ["--add-model", "gemini-pro", "--add-model", "gemini-flash"]))
    defer {
      try? Data().write(to: gate)
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, "gemini-pro")]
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
    let resetsAt = ISO8601DateFormatter().string(from: world.now + 60)
    let statusRaw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H","resetsAt":"\#(resetsAt)"}]},"#
      + #"{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(
        try XCTUnwrap(HarnessJSONValue.parse(line: Data(statusRaw.utf8)))))

    hub.submitHuman("!await-file \(gate.path)\n!prompt-error -32003 {}")
    pumpMain(until: { agyLog.texts.count == 1 })
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: adapter))
    try Data().write(to: gate)
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })

    world.now += 65
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
      return XCTFail("既存枯渇枠の期限切れ後に枠特定不能上限が脱落して自動再送されないべき")
    }
    XCTAssertEqual(detail.candidates.map(\.reason), [.manualRetryRequired])
    XCTAssertEqual(agyLog.texts.count, 1)
  }

  func testEnteringRecoveryStopDoesNotRecordRetryForOutdatedTargetAndUnidentifiedReserveStops()
    throws
  {
    try checkOutdatedTargetDoesNotRecordStoppedRetry()
    try checkUnidentifiedWaitStopsImmediatelyWhenPoolIsReserved()
  }

  private func checkOutdatedTargetDoesNotRecordStoppedRetry() throws {
    let agyLog = HarnessPromptLog(name: "outdated-no-retry")
    let firstCmd = unprobeable(agyLog, extra: ["--add-model", "gemini-pro"])
    let secondCmd = unprobeable(agyLog, extra: ["--add-model", "gemini-pro", "--add-model", "m2"])
    var currentCmd = firstCmd
    let runtime = try runtimeForLimit(firstCmd)
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = currentCmd
      return EffectiveSettings(layer)
    }
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher {
            runtime.effectiveSettingsForWorkspace(UUID())
          }))
    }
    let firstAdapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: firstAdapter))
    currentCmd = secondCmd
    hub.submitHuman("!say 停止")
    pumpMain(until: { hub.rootExhaustedStopBanner != nil })
    hub.dismissRootExhaustedStopBanner()

    var recovered: [String] = []
    let observer = hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items.map(\.text) }
    }
    defer { hub.removeObserver(observer) }
    currentCmd = firstCmd
    hub.submitHuman("!say 再試行不可")
    pumpMain(until: { recovered == ["!say 再試行不可"] || !agyLog.texts.isEmpty })
    XCTAssertEqual(recovered, ["!say 再試行不可"])
    XCTAssertTrue(agyLog.texts.isEmpty, "旧接続先での停止では手動再試行権を記録しない")
  }

  private func checkUnidentifiedWaitStopsImmediatelyWhenPoolIsReserved() throws {
    let log = HarnessPromptLog(name: "unid-reserve")
    let command =
      HarnessAgyConversationCommands().first + " --add-model gemini-pro "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let provider = StubHarnessUsageProvider()
    let runtime = try runtimeForLimit(command, provider: provider)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy, "gemini-pro")])
    world.installTimer(on: hub)
    provider.outcomes.set([
      .agy: .loaded(
        pools: [
          HarnessFallbackFixtures.pool("gemini-pro", fiveHour: 10, resetsIn: nil),
          HarnessFallbackFixtures.pool("gemini-flash", fiveHour: 10, resetsIn: nil),
        ], overage: nil)
    ])
    Support.awaitMainVoid {
      await runtime.usageStore.refresh(kinds: [.agy], customAdapterCommands: [.agy: command]).value
    }
    provider.outcomes.set([.agy: .failed])
    hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })

    try runtime.configStore.setPoolReserved(true, kind: .agy, poolId: "gemini-pro")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
      return XCTFail("枠特定不能待機中に温存されたら即停止するべき")
    }
    XCTAssertEqual(detail.candidates.map(\.reason), [.poolReserved])
    XCTAssertEqual(log.texts.count, 1)
  }
}
