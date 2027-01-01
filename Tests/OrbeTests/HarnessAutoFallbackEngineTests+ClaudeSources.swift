import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private func openOtherClaude(in runtime: HarnessRuntime) throws {
    let first = runtime.effectiveSettingsForWorkspace(UUID())
    _ = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .claude, model: "default",
          launcher: runtime.makeAdapterLauncher { first }))
    }
  }

  func testOnlyTheWaitingParentsClaudeCommandCanReopenItsWeeklyPool() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let log = HarnessPromptLog()
    let base =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --add-model default --default-model-description "
    var other = base + "Opus"
    let command =
      base + "Sonnet " + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let workspace = UUID()
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandClaude] = id == workspace ? command : other
      settings[SettingKeys.harnessAdapterCommandCodex] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
      return EffectiveSettings(settings)
    }
    try openOtherClaude(in: runtime)
    let parent = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, kind: .codex)
    let world = HarnessFallbackWorld(chain: [
      Support.fake(.codex), Support.fake(.claude, "default"),
    ])
    world.installTimer(on: parent)
    try runtime.configStore.setGlobalFallbackPriority(world.chain)
    func fetch(_ name: String, from command: String) {
      provider.outcomes.set([.claude: .fetched(choice: claudeDefaultChoice(name), origin: .acp)])
      Support.awaitMainVoid {
        _ = await runtime.modelProbeStore.fetchModels(
          for: .claude, customAdapterCommand: command,
          workspaceId: workspace, condition: .always)
      }
    }
    fetch("Opus", from: command)
    publishExhaustion("seven_day_opus", in: runtime)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-small",
        sessionModelHints: nil,
        detail: .init(
          poolId: "codex", meterId: nil, resetsAt: nil,
          rateLimit: nil, source: .acpError)))
    parent.submitHuman("!say 再開")
    pumpMain(until: { !world.pendingTimers.isEmpty || !Probe.outcomes(parent).isEmpty })
    XCTAssertTrue(Probe.isWaitingRecovery(parent))
    other = base + "Sonnet"
    try openOtherClaude(in: runtime)
    XCTAssertEqual(runtime.hubRegistry.quotaModelHints().claudeDefaultDescription, "Sonnet")
    XCTAssertTrue(Probe.isWaitingRecovery(parent))
    XCTAssertTrue(log.texts.isEmpty)
    fetch("Sonnet", from: command)
    Support.waitForOutcomes(in: parent, atLeast: 1)
    XCTAssertEqual(parent.sessionSnapshot(id: "s1")?.kind, .claude)
    XCTAssertEqual(log.texts.count, 1)
    XCTAssertFalse(Probe.isWaitingRecovery(parent))
  }

  func testChildsVerifiedClaudeCommandDoesNotOverrideItsParentsConnectedWeeklyPool() throws {
    let requests = HarnessRequestLog()
    let command =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --add-model default --default-model-description Sonnet "
      + requests.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let script = try makeClaudeDefaultQuotaScript()
    let other = "'\(script)' 'Opus 4.6' '2099-01-01T00:00:00Z' 100"
    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    var current = command
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, model: "default",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            return try resolver.resolveCommand(
              for: .claude, customCommand: current, path: "/usr/bin:/bin")
          }))
    }
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [
      Support.fake(.codex), Support.fake(.claude, "default"),
    ])
    world.install(on: hub)
    hub.probeSourceProvider = {
      .init(kind: $0, customAdapterCommand: $0 == .claude ? current : nil)
    }
    hub.onUsageSignal = { signal in
      guard case .quotaStatusUpdated(kind: .claude, let status, _) = signal else { return }
      let quota = HarnessQuotaNormalizationResult(acpStatus: status, kind: .claude)
      world.quotas[.claude] = HarnessFallbackFixtures.quota(.claude, pools: quota.pools)
    }
    current = other
    world.reserved = [.init(kind: .claude, poolId: "seven_day_opus")]
    world.modelHints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "prompt": "!prompt-error -32003 {}"]))
    pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "子の回復待ち")
    world.reserved.removeAll()
    world.exhaust(.codex)
    world.fireLatestTimer()
    pumpMain(until: { world.timers.count >= 2 || !Probe.outcomes(hub, "s2").isEmpty }, "子の週間枠の確認")
    XCTAssertTrue(Probe.isWaitingRecovery(hub, "s2"))
    requests.clear()
    hub.submitHuman("!say 親の次の入力")
    pumpMain(until: { Probe.outcomes(hub).count == 2 || Probe.isWaitingRecovery(hub) }, "親の配信判定")
    XCTAssertEqual(requests.sent.filter { $0 == "session/prompt" }.count, 1)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(Probe.isWaitingRecovery(hub, "s2"))
  }
}

extension HarnessAutoFallbackEngineTests {
  func testWaitingClaudeConnectionReevaluatesItsOwnReportedDefaultAfterSettingsChange() throws {
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let log = HarnessPromptLog()
    let base =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --add-model default --default-model-description "
    let update = TestScratch.caseDir.appendingPathComponent("claude-options.json")
    let arguments = log.launchArguments + ["--config-update-file", update.path]
    let command = base + "Opus " + arguments.map(ShellWord.quoted).joined(separator: " ")
    var current = command
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = current
      return EffectiveSettings(layer)
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.claude, "default")])
    let workspace = UUID()
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: workspace, kind: .claude, model: "default",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    world.installTimer(on: hub)
    current = base + "Sonnet"
    try openOtherClaude(in: runtime)
    publishExhaustion("seven_day_opus", in: runtime)
    hub.submitHuman("!say 再開")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, "接続先の週間枠で待機")
    let options: [[String: Any]] = [
      [
        "id": "model", "name": "Model", "type": "select", "category": "model",
        "currentValue": "default",
        "options": [
          ["value": "default", "name": "Default", "description": "Sonnet"]
        ],
      ]
    ]
    try JSONSerialization.data(withJSONObject: options).write(to: update, options: .atomic)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.texts, ["!say 再開"])
  }
}
