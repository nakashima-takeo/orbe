import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private enum ExplicitSwitchPath: CaseIterable {
    case handoff
    case setModel
    case confirmCurrent
  }

  func testExplicitSelectionInExistingConversationAllowsManualRetryAcrossSwitchPaths() throws {
    for path in ExplicitSwitchPath.allCases {
      try checkExplicitSelectionManualRetry(path)
    }
  }

  private func checkExplicitSelectionManualRetry(_ path: ExplicitSwitchPath) throws {
    let agyLog = HarnessPromptLog(name: "explicit-\(path)-agy")
    let codexLog = HarnessPromptLog(name: "explicit-\(path)-codex")
    let (runtime, settings) = try makeDualCLILimitRuntime(agyLog: agyLog, codexLog: codexLog)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "claude-sonnet-4"),
      Support.fake(.agy, "gemini-pro"),
    ])
    let initialKind: HarnessAgentKind = path == .handoff ? .codex : .agy
    let initialModel =
      switch path {
      case .handoff: "fake-small"
      case .setModel: "claude-sonnet-4"
      case .confirmCurrent: "gemini-pro"
      }
    let hub = try openLimitHub(
      in: runtime, settings: settings, kind: initialKind, model: initialModel)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    try applyExplicitSelection(path, on: hub)
    hub.submitHuman("!say 明示再試行")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(agyLog.texts, ["!say 明示再試行"], "\(path)")
    XCTAssertTrue(codexLog.texts.isEmpty, "\(path)")
    let summary = runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
      forModel: "gemini-pro", hints: .empty)
    XCTAssertEqual(summary?.isExhausted ?? false, false, "\(path)")
  }

  func testStoppedRetryExpiresWhenAnotherCandidateOpensOrModelSwitchesButExplicitPersists() throws {
    for explicit in [false, true] {
      try checkStoppedRetryExpiryOnCandidateOpen(explicit: explicit)
    }
    try checkStoppedRetryExpiryAfterSwitchAndReReserve(viaHandoff: false)
    try checkStoppedRetryExpiryAfterSwitchAndReReserve(viaHandoff: true)
  }

  private func checkStoppedRetryExpiryAfterSwitchAndReReserve(viaHandoff: Bool) throws {
    let agyLog = HarnessPromptLog(name: "switch-expire-\(viaHandoff)-agy")
    let codexLog = HarnessPromptLog(name: "switch-expire-\(viaHandoff)-codex")
    let (runtime, settings) = try makeDualCLILimitRuntime(agyLog: agyLog, codexLog: codexLog)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let hub = try openLimitHub(
      in: runtime, settings: settings, kind: .agy, model: "gemini-pro")
    hub.submitHuman(#"!prompt-error -32003 {"poolId":"gemini"}"#)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertNotNil(hub.rootExhaustedStopBanner)
    if viaHandoff {
      let switched = try Support.awaitMain {
        await hub.handoffRoot(to: .codex, model: .explicit("fake-small"), origin: .manual)
      }
      XCTAssertEqual(switched, .switched(kind: .codex, model: "fake-small"))
      XCTAssertNil(hub.rootExhaustedStopBanner)
      let back = try Support.awaitMain {
        await hub.handoffRoot(to: .agy, model: .explicit("gemini-pro"), origin: .automatic)
      }
      XCTAssertEqual(back, .switched(kind: .agy, model: "gemini-pro"))
    } else {
      XCTAssertEqual(
        try Support.awaitMain { await hub.setModel("claude-sonnet-4", origin: .manual) },
        .switched("claude-sonnet-4"))
      XCTAssertNil(hub.rootExhaustedStopBanner)
      XCTAssertEqual(
        try Support.awaitMain { await hub.setModel("gemini-pro", origin: .automatic) },
        .switched("gemini-pro"))
    }
    hub.submitHuman("!say 失効後の入力")
    pumpMain(until: { hub.rootExhaustedStopBanner != nil || agyLog.texts.count == 2 })
    XCTAssertNotNil(hub.rootExhaustedStopBanner)
    XCTAssertEqual(agyLog.texts.count, 1)
  }

  private func checkStoppedRetryExpiryOnCandidateOpen(explicit: Bool) throws {
    let agyLog = HarnessPromptLog(name: "expire-\(explicit)-agy")
    let codexLog = HarnessPromptLog(name: "expire-\(explicit)-codex")
    let (runtime, settings) = try makeDualCLILimitRuntime(agyLog: agyLog, codexLog: codexLog)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    try runtime.configStore.setPoolReserved(true, kind: .codex, poolId: "codex")
    let hub = try openLimitHub(
      in: runtime, settings: settings, kind: .agy, model: "gemini-pro")
    let failure = #"!prompt-error -32003 {"poolId":"gemini"}"#
    hub.submitHuman(failure)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertNotNil(hub.rootExhaustedStopBanner)
    hub.dismissRootExhaustedStopBanner()
    if explicit {
      XCTAssertEqual(try Support.awaitMain { await hub.confirmCurrentModel() }, .changed)
    }
    try runtime.configStore.setPoolReserved(false, kind: .codex, poolId: "codex")
    if !explicit {
      try runtime.configStore.setPoolReserved(true, kind: .codex, poolId: "codex")
      hub.submitHuman("!say 再温存後の入力")
      pumpMain(until: { hub.rootExhaustedStopBanner != nil || agyLog.texts.count == 2 })
      XCTAssertNotNil(hub.rootExhaustedStopBanner, "別候補回復で停止再試行権が失効し再温存後は停止するべき")
      XCTAssertEqual(agyLog.texts, [failure])
      try runtime.configStore.setPoolReserved(false, kind: .codex, poolId: "codex")
    }
    hub.submitHuman("!say 次の入力")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    if explicit {
      XCTAssertEqual(agyLog.texts, [failure, "!say 次の入力"])
      XCTAssertTrue(codexLog.texts.isEmpty)
    } else {
      XCTAssertEqual(agyLog.texts, [failure])
      XCTAssertEqual(codexLog.texts, ["!say 次の入力"])
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .codex)
    }
  }

  func testSendingRestoredQueuedInputUsesExplicitAgyManualRetry() throws {
    let agyLog = HarnessPromptLog(name: "restored-retry-agy")
    let codexLog = HarnessPromptLog(name: "restored-retry-codex")
    let (runtime, settings) = try makeDualCLILimitRuntime(agyLog: agyLog, codexLog: codexLog)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    let hub = try openLimitHub(
      in: runtime, settings: settings, kind: .agy, model: "gemini-pro")
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    let conversationId = try XCTUnwrap(UUID(uuidString: hub.conversationId))
    let queuedId = UUID()
    var saved = [QueuedInstruction(id: queuedId, text: "!say 復元予約")]
    let body = HarnessTabBody(
      conversationId: conversationId, cwd: hub.cwd, binding: .dormant)
    defer { body.detachForClose() }
    body.savedQueue = { saved }
    body.saveQueue = { saved = $0 }
    body.attachHub(hub)
    XCTAssertEqual(body.queuedInputs.map(\.id), [queuedId])
    XCTAssertEqual(body.queuedInputs.map(\.isRestored), [true])

    XCTAssertEqual(try Support.awaitMain { await hub.confirmCurrentModel() }, .changed)
    body.sendQueuedNow(queuedId)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(agyLog.texts, ["!say 復元予約"])
    XCTAssertTrue(codexLog.texts.isEmpty)
    XCTAssertTrue(saved.isEmpty)
    let summary = runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
      forModel: "gemini-pro", hints: .empty)
    XCTAssertEqual(summary?.isExhausted ?? false, false)
  }

  func testQueueHumanPreservesAgyRecoveryWaitAndAppliesStoppedRetryWhenRootIsIdle() throws {
    let log = HarnessPromptLog(name: "queue-agy-recovery")
    let command =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let settings = runtime.effectiveSettingsForWorkspace(UUID())
    let hub = try openLimitHub(
      in: runtime, settings: settings, kind: .agy, model: "gemini-pro")
    world.installTimer(on: hub)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "secondary", resetsAt: world.now + 60, rateLimit: nil,
          source: .acpError),
        agyAdapterCommand: adapter))
    let failure = #"!prompt-error -32003 {"poolId":"gemini","meterId":"primary"}"#
    hub.submitHuman(failure)
    pumpMain(until: { world.pendingTimers.count == 1 }, "期限あり上限の回復待ち")

    let queuedId = UUID()
    XCTAssertTrue(hub.queueHuman("!say 予約", id: queuedId))
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), [failure, "!say 予約"])
    XCTAssertEqual(hub.queuedHumanInputs.last?.id, queuedId)
    XCTAssertTrue(hub.cancelQueued(queuedId))
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), [failure])
    XCTAssertTrue(Probe.isWaitingRecovery(hub))

    world.now += 65
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertNotNil(hub.rootExhaustedStopBanner)

    XCTAssertTrue(hub.queueHuman("!say 手動再試行", id: UUID()))
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertNil(hub.rootExhaustedStopBanner)
    XCTAssertEqual(log.texts, [failure, "!say 手動再試行"])
    let summary = runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
      forModel: "gemini-pro", hints: .empty, at: world.now)
    XCTAssertEqual(summary?.isExhausted ?? false, false)
  }

  private func makeDualCLILimitRuntime(
    agyLog: HarnessPromptLog, codexLog: HarnessPromptLog
  ) throws -> (HarnessRuntime, EffectiveSettings) {
    let agyCmd =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy "
      + "--add-model gemini-pro --add-model claude-sonnet-4 "
      + agyLog.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(agyCmd)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    layer[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex "
      + codexLog.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    return (runtime, settings)
  }

  private func openLimitHub(
    in runtime: HarnessRuntime, settings: EffectiveSettings,
    kind: HarnessAgentKind, model: String
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: kind, model: model,
          launcher: runtime.makeAdapterLauncher { settings }))
    }
  }

  private func applyExplicitSelection(
    _ path: ExplicitSwitchPath, on hub: HarnessHub
  ) throws {
    switch path {
    case .handoff:
      let result = try Support.awaitMain {
        await hub.handoffRoot(to: .agy, model: .explicit("gemini-pro"), origin: .manual)
      }
      XCTAssertEqual(result, .switched(kind: .agy, model: "gemini-pro"))
    case .setModel:
      let result = try Support.awaitMain {
        await hub.setModel("gemini-pro", origin: .manual)
      }
      XCTAssertEqual(result, .switched("gemini-pro"))
    case .confirmCurrent:
      let result = try Support.awaitMain { await hub.confirmCurrentModel() }
      XCTAssertEqual(result, .changed)
    }
  }
}
