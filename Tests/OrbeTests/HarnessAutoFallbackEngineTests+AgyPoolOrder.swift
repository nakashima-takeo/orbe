import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private func configureAgy(
    _ runtime: HarnessRuntime, command: @escaping () -> String, fallback: HarnessPromptLog
  ) throws {
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = command()
      layer[SettingKeys.harnessAdapterCommandCodex] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex "
        + fallback.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      return EffectiveSettings(layer)
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.agy, "claude-sonnet-4"), Support.fake(.codex),
    ])
  }

  private func agyCommand(_ log: HarnessRequestLog) -> String {
    "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model gemini-pro --add-model claude-sonnet-4 "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
  }

  func testWarningIncludesAnotherConversationsLaterAgyPoolLimit() throws {
    for notifies in [true, false] {
      let provider = StubHarnessUsageProvider()
      HarnessUsageProviderFactory.makeOverride = { provider }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      let gate = AsyncGate()
      defer {
        gate.release()
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let requests = HarnessRequestLog()
      requests.clear()
      let command = agyCommand(requests)
      let fallback = HarnessPromptLog(name: "warning-\(notifies)")
      try configureAgy(runtime, command: { command }, fallback: fallback)
      let workspace = UUID()
      let hub = try HarnessAgyConversationCommands().open(
        in: runtime, workspace: workspace, model: "gemini-pro")
      let settings = runtime.effectiveSettingsForWorkspace(workspace)
      let other = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .agy, model: "claude-sonnet-4",
            autoFallbackDisabled: true, launcher: runtime.makeAdapterLauncher { settings }))
      }
      provider.gates.set([gate])
      provider.outcomes.set([
        .agy: .loaded(
          pools: [
            HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil),
            HarnessFallbackFixtures.pool("3p", fiveHour: 10, resetsIn: nil),
          ], overage: nil)
      ])
      requests.clear()
      hub.submitHuman("!say ⚠ Quota exceeded.")
      pumpMain(until: { gate.hasEntered }, "Gemini の警告確認開始")
      if notifies {
        other.submitHuman(#"!prompt-error -32003 {"poolId":"3p"}"#)
        Support.waitForOutcomes(in: other, atLeast: 1)
      }
      gate.release()
      pumpMain(until: { !Probe.outcomes(hub).isEmpty || Probe.isWaitingRecovery(hub) }, "切替後の配信")
      XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), notifies ? [.codex] : [])
      XCTAssertEqual(Probe.modelSwitches(hub).map(\.current), notifies ? [] : ["claude-sonnet-4"])
      XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, 2)
      XCTAssertEqual(fallback.texts.count, notifies ? 1 : 0)
      XCTAssertEqual(Probe.outcomes(hub).count, 1)
    }
  }

  func testBeforeDeliveryAgyModelChangeUsesTheRemainingQuotaOfTheConnection() throws {
    for exhausted in [true, false] {
      let provider = StubHarnessUsageProvider()
      HarnessUsageProviderFactory.makeOverride = { provider }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let requests = HarnessRequestLog()
      requests.clear()
      let first = agyCommand(requests)
      let second = first + " --add-model other"
      var current = first
      let fallback = HarnessPromptLog(name: "delivery-\(exhausted)")
      try configureAgy(runtime, command: { current }, fallback: fallback)
      let hub = try HarnessAgyConversationCommands().open(
        in: runtime, workspace: UUID(), model: "gemini-pro")
      hub.submitHuman("!say 初回")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      current = second
      pumpMain(until: { runtime.usageStore.canRefreshManually })
      for (command, limited) in [(first, exhausted), (second, !exhausted)] {
        provider.outcomes.set([
          .agy: .loaded(
            pools: [
              HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil),
              HarnessFallbackFixtures.pool("3p", fiveHour: limited ? 100 : 10, resetsIn: nil),
            ], overage: nil)
        ])
        Support.awaitMainVoid {
          await runtime.usageStore.refresh(kinds: [.agy], customAdapterCommands: [.agy: command])
            .value
        }
      }
      requests.clear()
      hub.submitHuman("!say 追加")
      Support.waitForOutcomes(in: hub, atLeast: 2)
      XCTAssertEqual(
        requests.sent.filter { $0 == "model=claude-sonnet-4" }.count, exhausted ? 0 : 1)
      XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, exhausted ? 0 : 1)
      XCTAssertFalse(requests.sent.contains("session/new"))
      XCTAssertEqual(fallback.texts.count, exhausted ? 1 : 0)
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, exhausted ? .codex : .agy)
    }
  }
}

extension HarnessAutoFallbackEngineTests {
  func testAgyLimitArrivingDuringModelSwitchPreventsResendAndReselection() throws {
    for rejectsFirst in [false, true] {
      let provider = StubHarnessUsageProvider()
      HarnessUsageProviderFactory.makeOverride = { provider }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      let gate = TestScratch.caseDir.appendingPathComponent("model-\(rejectsFirst)")
      defer {
        try? Data().write(to: gate)
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      try Data().write(to: gate)
      let requests = HarnessRequestLog()
      let command =
        agyCommand(requests) + " --model-gate " + ShellWord.quoted(gate.path)
        + " --add-model gpt-5" + (rejectsFirst ? " --reject-model claude-sonnet-4" : "")
      let fallback = HarnessPromptLog(name: "late-\(rejectsFirst)")
      try configureAgy(runtime, command: { command }, fallback: fallback)
      try runtime.configStore.setGlobalFallbackPriority([
        Support.fake(.agy, "claude-sonnet-4"), Support.fake(.agy, "gpt-5"), Support.fake(.codex),
      ])
      let workspace = UUID()
      let hub = try HarnessAgyConversationCommands().open(
        in: runtime, workspace: workspace, model: "gemini-pro")
      let settings = runtime.effectiveSettingsForWorkspace(workspace)
      let other = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .agy, model: "gpt-5",
            autoFallbackDisabled: true, launcher: runtime.makeAdapterLauncher { settings }))
      }
      provider.outcomes.set([
        .agy: .loaded(
          pools: [
            HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil),
            HarnessFallbackFixtures.pool("3p", fiveHour: 10, resetsIn: nil),
          ], overage: nil)
      ])
      requests.clear()
      try FileManager.default.removeItem(at: gate)
      let prompt = "!say ⚠ Quota exceeded."
      hub.submitHuman(prompt)
      pumpMain(until: { requests.sent.contains("model=claude-sonnet-4") }, "切替要求の到達")
      other.submitHuman(#"!prompt-error -32003 {"poolId":"3p"}"#)
      Support.waitForOutcomes(in: other, atLeast: 1)
      try Data().write(to: gate)
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, 2)
      XCTAssertFalse(requests.sent.contains("model=gpt-5"))
      XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
      XCTAssertEqual(fallback.texts, [prompt])
      XCTAssertEqual(Probe.deliveredCount(hub), 1)
    }
  }

  func testAgyInitialAndUpdatedQuotaStatusBlockOnlyTheReportingCommand() throws {
    for initial in [true, false] {
      let provider = StubHarnessUsageProvider()
      provider.outcomes.set([.agy: .failed])
      HarnessUsageProviderFactory.makeOverride = { provider }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let status =
        #"{"pools":[{"poolId":"gemini","state":"exhausted","meters":["#
        + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
      let command =
        HarnessAgyConversationCommands().first
        + (initial ? " --initial-quota --quota-json " + ShellWord.quoted(status) : "")
      let id = UUID()
      runtime.effectiveSettingsForWorkspace = { workspace in
        var layer = SettingsLayer()
        layer[SettingKeys.harnessAdapterCommandAgy] =
          workspace == id ? command : command + " --add-model other"
        return EffectiveSettings(layer)
      }
      var changes = [HarnessFallbackPolicyChangeReason]()
      runtime.onFallbackPolicyChanged = { changes.append($0) }
      let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: id)
      if !initial {
        hub.submitHuman("!quota-push " + status)
        Support.waitForOutcomes(in: hub, atLeast: 1)
      }
      for workspace in [id, UUID()] {
        let policy = runtime.fallbackLaunchContext(workspaceId: workspace).policy
        let target = HarnessFallbackEvaluator.evaluate(
          kind: .agy, model: "gemini-pro", policy: policy)
        XCTAssertEqual(target.isLaunchable, workspace != id)
      }
      XCTAssertEqual(changes.filter { $0 == .usage(.agy) }.count, 1)
    }
  }
}

extension HarnessAutoFallbackEngineTests {
  func testWarningAfterPathChangeOnlyAppliesNotificationsSinceVerificationStarted() throws {
    for (reported, later) in [(100, false), (10, true), (10, false)] {
      let provider = StubHarnessUsageProvider()
      HarnessUsageProviderFactory.makeOverride = { provider }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      let gate = AsyncGate()
      defer {
        gate.release()
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let root = TestScratch.caseDir.appendingPathComponent(UUID().uuidString)
      let first = root.appendingPathComponent("first")
      let second = root.appendingPathComponent("second")
      let log = HarnessPromptLog(name: root.lastPathComponent + "-agy")
      let fallback = HarnessPromptLog(name: root.lastPathComponent + "-codex")
      let script =
        "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy "
        + "--add-model gemini-pro --add-model claude-sonnet-4 "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ") + "\n"
      try HarnessAdapterTestSupport.makeExecutable(in: first, name: "agy", body: script)
      let command = "PATH=\(ShellWord.quoted(second.path + ":" + first.path)) agy acp"
      try configureAgy(runtime, command: { command }, fallback: fallback)
      let workspace = UUID()
      let hub = try HarnessAgyConversationCommands().open(
        in: runtime, workspace: workspace, model: "gemini-pro")
      let settings = runtime.effectiveSettingsForWorkspace(workspace)
      let connected = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      func notify(_ used: Int) throws {
        let status =
          #"{"pools":[{"poolId":"3p","state":"available","meters":["#
          + #"{"meterId":"primary","window":"PT5H","usedPercent":\#(used)}]}]}"#
        let value = try XCTUnwrap(HarnessJSONValue.parse(line: Data(status.utf8)))
        let patch = try XCTUnwrap(HarnessACPDecode.quotaStatus(value))
        runtime.usageStore.handleSignal(
          .quotaStatusUpdated(kind: .agy, status: patch, agyAdapterCommand: connected))
      }
      try notify(10)
      try HarnessAdapterTestSupport.makeExecutable(in: second, name: "agy")
      provider.gates.set([gate])
      provider.outcomes.set([
        .agy: .loaded(
          pools: ["gemini", "3p"].map {
            HarnessFallbackFixtures.pool($0, fiveHour: $0 == "3p" ? reported : 100, resetsIn: nil)
          }, overage: nil)
      ])
      hub.submitHuman("!say ⚠ Quota exceeded.")
      pumpMain(until: { gate.hasEntered }, "接続先の上限確認")
      if later { try notify(100) }
      gate.release()
      Support.waitForOutcomes(in: hub, atLeast: 1)
      let switched = reported == 10 && !later
      XCTAssertEqual(
        log.models, switched ? ["gemini-pro", "claude-sonnet-4"] : ["gemini-pro"])
      XCTAssertEqual(fallback.texts.count, switched ? 0 : 1)
    }
  }
}
