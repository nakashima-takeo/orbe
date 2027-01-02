import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testCurrentModelNilSpecificPoolLimitSwitchesToHealthySameFamilyPoolWithoutRecoveryWait()
    throws
  {
    let log = HarnessPromptLog(name: "nil-model-specific-pool")
    let command = unprobeable(
      log, extra: ["--add-model", "gemini-pro", "--add-model", "gemini-flash"])
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, "gemini-pro"), Support.fake(.agy, "gemini-flash")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    world.installTimer(on: hub)
    let adapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)
    let raw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: adapter))
    hub.rootSession.currentModel = nil

    hub.submitHuman(
      #"!prompt-error-on agy/gemini-pro -32003 {"poolId":"gemini-pro"}\#n!say 健全別枠へ切替"#)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertTrue(world.pendingTimers.isEmpty)
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("健全な gemini-flash へ即座に切り替わるべき: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(log.models, ["gemini-pro", "gemini-flash"])
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, "gemini-flash")
  }

  func testCurrentModelNilUnidentifiedAgyLimitStopsWithoutLoopAndAllowsThirdPartyFallback() throws {
    try checkCurrentModelNilUnidentifiedLimit(allowsThirdPartyFallback: false)
    try checkCurrentModelNilUnidentifiedLimit(allowsThirdPartyFallback: true)
  }

  private func checkCurrentModelNilUnidentifiedLimit(allowsThirdPartyFallback: Bool) throws {
    let log = HarnessPromptLog(name: "nil-model-\(allowsThirdPartyFallback)")
    let command = unprobeable(
      log, extra: ["--add-model", "gemini-pro", "--add-model", "gemini-flash"])
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain =
      allowsThirdPartyFallback
      ? [Support.fake(.agy, "gemini-pro"), Support.fake(.agy, "claude-sonnet-4")]
      : [Support.fake(.agy, "gemini-pro"), Support.fake(.agy, "gemini-flash")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    world.installTimer(on: hub)
    let adapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)
    let raw =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"available","meters":["#
      + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: status, agyAdapterCommand: adapter))
    hub.rootSession.currentModel = nil

    hub.submitHuman("!prompt-error-on agy/gemini-pro -32003 {}\n!say 切替完了")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertTrue(world.pendingTimers.isEmpty)
    if allowsThirdPartyFallback {
      guard case .completed = Probe.outcomes(hub).last else {
        return XCTFail("3p 候補へフォールバックして完了するべき: \(Probe.outcomes(hub))")
      }
      XCTAssertEqual(log.models, ["gemini-pro", "claude-sonnet-4"])
    } else {
      guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
        return XCTFail("3p 候補がなければ 300 秒ループせず停止するべき: \(Probe.outcomes(hub))")
      }
      XCTAssertEqual(detail.candidates.map(\.reason), [.manualRetryRequired, .manualRetryRequired])
      XCTAssertEqual(log.models, ["gemini-pro"])
    }
  }

  func testDefaultModelAgyRecordsLimitAndClearsOnDefaultManualRetry() throws {
    let log = HarnessPromptLog(name: "default-model-retry")
    let command = unprobeable(log, extra: ["--add-model", "default"])
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "default")])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "default")
    let adapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)

    hub.submitHuman("!prompt-error -32003 {}")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let recorded = try XCTUnwrap(runtime.usageStore.agyQuota(for: adapter))
    XCTAssertEqual(recorded.pools.map(\.id), ["gemini"])
    XCTAssertTrue(recorded.exhaustionSummary(forModel: "default", hints: .empty).isExhausted)

    hub.submitHuman("!say 既定再試行")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(log.texts.last, "!say 既定再試行")
    XCTAssertEqual(
      runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
        forModel: "default", hints: .empty
      ).isExhausted ?? false,
      false)
  }

  func testDraftDefaultAgyManualRetryActivatesAfterModelResolvesAndRejectsAddedPool() throws {
    let status =
      #"{"pools":["#
      + #"{"poolId":"gemini-pro","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]},"#
      + #"{"poolId":"gemini-flash","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    let log = HarnessPromptLog(name: "draft-default-multi")
    let runtime = try runtimeForLimit(
      unprobeable(
        log,
        extra: [
          "--add-model", "gemini-pro", "--add-model", "gemini-flash",
          "--initial-quota", "--quota-json", status,
        ]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    let workspace = UUID()
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    let seed = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, model: "gemini-pro")
    let policy = runtime.fallbackPolicyContext(
      settings: settings, adapterStatuses: runtime.inspectAdapters(settings: settings),
      cwd: seed.cwd)
    let draftDefaultLimit = try XCTUnwrap(
      HarnessFallbackEvaluator.evaluate(kind: .agy, model: nil, policy: policy).retryLimit)
    XCTAssertEqual(Set(draftDefaultLimit.pools.map(\.poolId)), ["gemini-pro", "gemini-flash"])

    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, model: "gemini-pro")
    hub.submitHuman("!say 下書き既定再試行", retryLimit: draftDefaultLimit)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .agy)
    XCTAssertEqual(log.texts, ["!say 下書き既定再試行"])
    let adapter = try XCTUnwrap(seed.rootSession.connection?.adapterCommand)
    let after = try XCTUnwrap(runtime.usageStore.agyQuota(for: adapter))
    XCTAssertEqual(after.pools.map(\.id), ["gemini-flash"])

    let flashOnlyLimit = try XCTUnwrap(
      HarnessFallbackEvaluator.evaluate(
        kind: .agy, model: "gemini-flash",
        policy: runtime.fallbackPolicyContext(
          settings: settings, adapterStatuses: runtime.inspectAdapters(settings: settings),
          cwd: seed.cwd)
      ).retryLimit)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    let third = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, model: "gemini-flash")
    third.submitHuman("!say 新枠追加後は拒否", retryLimit: flashOnlyLimit)
    Support.waitForOutcomes(in: third, atLeast: 1)
    XCTAssertEqual(third.sessionSnapshot(id: "s1")?.kind, .codex)
    XCTAssertEqual(log.texts.count, 1)
  }
}

extension HarnessAutoFallbackEngineTests {
  private struct EmptyChainCase {
    let name: String
    let kind: HarnessAgentKind
    let model: String
    let probeable: Bool
    let detail: String
    let expectsManualRetryStop: Bool
  }

  func testEmptyChainDeliveredTurnQuotaFailuresRecoverQueuedInputsWithoutAutoSend() throws {
    let cases: [EmptyChainCase] = [
      .init(
        name: "claude", kind: .claude, model: "fake-small", probeable: false, detail: "{}",
        expectsManualRetryStop: false),
      .init(
        name: "agy-probeable", kind: .agy, model: "gemini-pro", probeable: true,
        detail: #"{"poolId":"gemini"}"#, expectsManualRetryStop: false),
      .init(
        name: "agy-shared", kind: .agy, model: "gemini-pro", probeable: false,
        detail: #"{"poolId":"gemini"}"#, expectsManualRetryStop: true),
      .init(
        name: "agy-unid", kind: .agy, model: "fake-small", probeable: false, detail: "{}",
        expectsManualRetryStop: true),
    ]
    for item in cases {
      try checkEmptyChainDeliveredTurnRecovery(item)
    }
  }

  private func checkEmptyChainDeliveredTurnRecovery(_ item: EmptyChainCase) throws {
    let gate = TestScratch.caseDir.appendingPathComponent("empty-\(item.name)-\(UUID().uuidString)")
    let log = HarnessPromptLog(name: "empty-\(item.name)")
    let agyCommand =
      item.probeable
      ? HarnessAgyConversationCommands().first + " --add-model gemini-pro "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      : unprobeable(log, extra: item.model == "gemini-pro" ? ["--add-model", "gemini-pro"] : [])
    let claudeCommand =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(agyCommand)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = agyCommand
    layer[SettingKeys.harnessAdapterCommandClaude] = claudeCommand
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    defer {
      try? Data().write(to: gate)
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), kind: item.kind, model: item.model)
    var recovered: [String] = []
    let observer = hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items.map(\.text) }
    }
    defer { hub.removeObserver(observer) }

    hub.submitHuman("!await-file \(gate.path)\n!prompt-error -32003 \(item.detail)")
    pumpMain(until: { log.texts.count == 1 })
    XCTAssertTrue(hub.queueHuman("!say 予約", id: UUID()))
    try Data().write(to: gate)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(recovered, ["!say 予約"], item.name)
    XCTAssertEqual(log.texts.count, 1, item.name)
    XCTAssertEqual(Probe.outcomes(hub).count, 1, item.name)
    XCTAssertTrue(Probe.exhaustedLogs(hub).isEmpty, item.name)
    guard case .failed(_, _, let detail) = Probe.outcomes(hub).last else {
      return XCTFail("失敗終了するべき (\(item.name))")
    }
    if item.expectsManualRetryStop {
      XCTAssertEqual(detail?.candidates.map(\.reason), [.manualRetryRequired], item.name)
      XCTAssertNotNil(hub.rootExhaustedStopBanner, item.name)
    } else {
      XCTAssertNil(detail, item.name)
      XCTAssertNil(hub.rootExhaustedStopBanner, item.name)
    }
  }

  func testAutoFallbackDisabledDeliveredTurnQuotaFailuresRecoverQueuedInputs() throws {
    for kind in [HarnessAgentKind.claude, .agy] {
      let gate = TestScratch.caseDir.appendingPathComponent("pin-\(kind)-\(UUID().uuidString)")
      let log = HarnessPromptLog(name: "pin-\(kind)")
      let agyCmd = unprobeable(log, extra: ["--add-model", "gemini-pro"])
      let claudeCmd =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      let runtime = try runtimeForLimit(agyCmd)
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = agyCmd
      layer[SettingKeys.harnessAdapterCommandClaude] = claudeCmd
      let settings = EffectiveSettings(layer)
      runtime.effectiveSettingsForWorkspace = { _ in settings }
      defer {
        try? Data().write(to: gate)
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      try runtime.configStore.setGlobalFallbackPriority([
        Support.fake(.claude), Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
      ])
      let model = kind == .agy ? "gemini-pro" : "fake-small"
      let hub = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: UUID(), kind: kind, model: model, autoFallbackDisabled: true,
            launcher: runtime.makeAdapterLauncher { settings }))
      }
      var recovered: [String] = []
      let observer = hub.addObserver { event in
        if case .recoveredInput(let items) = event { recovered += items.map(\.text) }
      }
      defer { hub.removeObserver(observer) }

      let detail = kind == .agy ? #"{"poolId":"gemini"}"# : "{}"
      hub.submitHuman("!await-file \(gate.path)\n!prompt-error -32003 \(detail)")
      pumpMain(until: { log.texts.count == 1 })
      XCTAssertTrue(hub.queueHuman("!say 予約", id: UUID()))
      try Data().write(to: gate)
      Support.waitForOutcomes(in: hub, atLeast: 1)

      XCTAssertEqual(recovered, ["!say 予約"], "\(kind)")
      XCTAssertEqual(log.texts.count, 1, "\(kind)")
      XCTAssertTrue(Probe.exhaustedLogs(hub).isEmpty, "\(kind)")
      guard case .failed(_, _, nil) = Probe.outcomes(hub).last else {
        return XCTFail("抑止時は通常失敗で予約回収のみ行う (\(kind))")
      }
      if kind == .agy {
        hub.submitHuman("!say 手動再試行")
        Support.waitForOutcomes(in: hub, atLeast: 2)
        XCTAssertEqual(log.texts.last, "!say 手動再試行")
      }
    }
  }
}
