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
    "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model claude-sonnet-4 "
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
      let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: workspace)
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
      let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: UUID())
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
