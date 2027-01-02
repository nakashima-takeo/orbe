import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testDisconnectedChildInRecoveryWaitFailsWithConnectionLostOnUnavailableResume() throws {
    let runtime = try runtimeForLimit(
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro")
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.codex), Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let parent = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), kind: .codex)
    world.installTimer(on: parent)
    let adapter = try runtime.adapterResolver.resolveCommand(
      for: .agy, settings: runtime.effectiveSettingsForWorkspace(parent.workspaceId)
    ).inDirectory(parent.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError),
        agyAdapterCommand: adapter))
    let reset = ISO8601DateFormatter().string(from: world.now + 60)
    let childPrompt =
      "!say 途中\n!prompt-error -32003 {\"poolId\":\"codex\",\"resetsAt\":\"\(reset)\"}"
    parent.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "prompt": childPrompt]))
    pumpMain(until: { Probe.isWaitingRecovery(parent, "s2") && world.pendingTimers.count == 1 })
    let child = try XCTUnwrap(parent.sessionById["s2"])
    Support.awaitMainVoid { await child.releaseConnection(exited: true) }
    XCTAssertEqual(child.process, .none)

    try runtime.configStore.setGlobalFallbackPriority([])
    Support.waitForOutcomes(in: parent, atLeast: 2)
    XCTAssertNil(child.pendingTurnContinuation)
    guard case .failed(let reason, _, nil) = Probe.outcomes(parent, "s2").last else {
      return XCTFail("切断された子は接続喪失で終了するべき: \(Probe.outcomes(parent, "s2"))")
    }
    XCTAssertEqual(reason, HarnessMessages.turnConnectionLostError)
    XCTAssertNotEqual(parent.sessionSnapshot(id: "s1")?.state, .waitingChild)
  }

  func testUndatedThresholdReachingAgyStopsAndClearsOnlyReachedPeriodOnManualRetry() throws {
    let agyLog = HarnessPromptLog(name: "threshold-manual-retry")
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", "gemini-pro"]))
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = unprobeable(
      agyLog, extra: ["--add-model", "gemini-pro"])
    layer[SettingKeys.harnessFallbackThreshold] = .percent85
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    world.installTimer(on: hub)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    let raw =
      #"{"pools":[{"poolId":"gemini","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":88,"window":"PT5H"},"#
      + #"{"meterId":"secondary","usedPercent":40,"window":"P7D"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: adapter))

    hub.submitHuman("!say 未送信")
    pumpMain(until: { hub.rootExhaustedStopBanner != nil || !world.pendingTimers.isEmpty })
    XCTAssertEqual(
      hub.rootExhaustedStopBanner?.candidates.map(\.reason), [.manualRetryRequired])
    XCTAssertTrue(world.pendingTimers.isEmpty, "未超過しきい値到達でも永久回復待ちに入らない")
    XCTAssertTrue(agyLog.texts.isEmpty)

    hub.submitHuman("!say 手動再試行")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(agyLog.texts, ["!say 手動再試行"])
    let pool = try XCTUnwrap(runtime.usageStore.agyQuota(for: adapter)?.pools.first)
    XCTAssertNil(pool.fiveHour)
    XCTAssertEqual(pool.weekly?.usedPercent, 40)
  }

  func testRestoredQueuedInputCannotBeSentNowDuringRecoveryWaitOrModelSwitch() throws {
    let agyLog = HarnessPromptLog(name: "restored-guard")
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
    let queuedId = UUID()
    var saved = [QueuedInstruction(id: queuedId, text: "!say 復元予約")]
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)), cwd: hub.cwd,
      binding: .dormant)
    defer { body.detachForClose() }
    body.savedQueue = { saved }
    body.saveQueue = { saved = $0 }
    body.attachHub(hub)
    XCTAssertEqual(body.queuedInputs.first?.isSendNowTarget, true)

    hub.rootSession.configChange = .model
    XCTAssertEqual(body.queuedInputs.first?.isSendNowTarget, false)
    body.sendQueuedNow(queuedId)
    XCTAssertEqual(saved.map(\.id), [queuedId])
    XCTAssertTrue(agyLog.texts.isEmpty)
    hub.rootSession.configChange = nil

    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError),
        agyAdapterCommand: adapter))
    hub.submitHuman("!say 回復待ち")
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
    XCTAssertEqual(body.queuedInputs.first(where: { $0.id == queuedId })?.isSendNowTarget, false)
    body.sendQueuedNow(queuedId)
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(saved.contains { $0.id == queuedId })
  }
}
