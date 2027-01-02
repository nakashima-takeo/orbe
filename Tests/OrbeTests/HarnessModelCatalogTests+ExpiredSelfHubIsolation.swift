import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelCatalogTests {
  func testExpiredSelfHubConnectionsDoNotShieldListModelsAgentSwitchOrLaunchHints() throws {
    let models = StubHarnessModelProbeProvider()
    let usage = StubHarnessUsageProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { usage }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try assertExpiredSelfHubListModelsAndAgent(in: runtime, models: models)
    try assertExpiredSelfHubCrossCLIChildAndLaunchHints(in: runtime)
  }

  private func assertExpiredSelfHubListModelsAndAgent(
    in runtime: HarnessRuntime, models: StubHarnessModelProbeProvider
  ) throws {
    let ws = UUID()
    let cmd = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex --add-model gpt-old"
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandCodex] = cmd
      layer[SettingKeys.harnessAdapterCommandClaude] = "'"
      layer[SettingKeys.harnessAdapterCommandAgy] = "'"
      return EffectiveSettings(layer)
    }
    let oldAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: ["--cli-style", "codex", "--add-model", "gpt-old"],
      customAdapterCommand: cmd)
    let hub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: ws, kind: .codex, model: "gpt-old", launcher: { _ in oldAdapter }))
    }
    defer {
      HarnessEngineTestSupport.awaitMainVoid {
        await runtime.hubRegistry.shutdown(conversationId: hub.conversationId)
      }
    }
    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(ws, affectsFront: true, commands: .matching(cmd)))
    let source = runtime.probeSource(for: .codex, workspaceId: ws)
    XCTAssertEqual(
      HarnessModelCatalog.resolveAgentOptions(
        for: .codex, caller: hub.rootSession, hub: hub, hubRegistry: runtime.hubRegistry,
        source: source
      ).source, .none)

    let sameCLISnapshot = runtime.modelCatalog(
      settings: runtime.effectiveSettingsForWorkspace(ws), workspaceId: ws, currentHub: hub)
    XCTAssertEqual(sameCLISnapshot.entry(for: .codex).optionSource, .live)
    XCTAssertTrue(sameCLISnapshot.entry(for: .codex).options.contains { $0.value == "gpt-old" })

    let newChoice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-new",
      options: [.init(value: "gpt-new", name: "New")])
    models.outcomes.set([
      .codex: .fetched(
        choice: newChoice, origin: .acp,
        efforts: [
          "gpt-new": .init(options: [.init(value: "xhigh", detail: nil)], recommended: "xhigh")
        ])
    ])
    let json = try HarnessEngineTestSupport.awaitMain {
      try await runtime.listModels(
        .init(cli: .codex, refresh: true), workspaceId: ws, currentHub: hub)
    }
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    let cli = try XCTUnwrap(
      root["clis"]?.arrayValue?.first { $0["cli"] == .string(HarnessAgentKind.codex.rawValue) })
    XCTAssertEqual(cli["currentModel"], .string("gpt-new"))
    XCTAssertEqual(cli["models"]?.arrayValue?.map { $0["id"] }, [.string("gpt-new")])
    XCTAssertEqual(cli["models"]?.arrayValue?.first?["efforts"], .array([.string("xhigh")]))

    let agentAfterProbe = HarnessModelCatalog.resolveAgentOptions(
      for: .codex, caller: hub.rootSession, hub: hub, hubRegistry: runtime.hubRegistry,
      source: source)
    XCTAssertEqual(agentAfterProbe.source, .cached)
    XCTAssertEqual(agentAfterProbe.modelNames, ["gpt-new"])
  }

  private func openReadyChild(in hub: HarnessHub, kind: HarnessAgentKind) throws -> HarnessSession {
    let child = HarnessSession(
      config: .init(
        id: "s2", seq: 2, kind: kind, parent: hub.rootSession, agentIdentity: nil,
        requestedInitialModel: nil, requestedInitialModelMode: .fallbackToCurrent,
        restoredModel: nil, restoredAgentSessionId: nil, restoredEntries: [],
        initialAgentDefinition: nil),
      host: hub)
    hub.registerSession(child)
    child.openWait(.parent)
    try HarnessEngineTestSupport.awaitMain { try await child.open() }
    XCTAssertEqual(child.process, .ready)
    return child
  }

  private func assertExpiredSelfHubCrossCLIChildAndLaunchHints(
    in runtime: HarnessRuntime
  ) throws {
    let ws = UUID()
    let codexCmd = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let claudeCmd = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandCodex] = codexCmd
      layer[SettingKeys.harnessAdapterCommandClaude] = claudeCmd
      layer[SettingKeys.harnessAdapterCommandAgy] = "'"
      return EffectiveSettings(layer)
    }
    let codexAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath, arguments: ["--cli-style", "codex"],
      customAdapterCommand: codexCmd)
    let claudeAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: [
        "--cli-style", "claude", "--add-model", "default",
        "--default-model-description", "Opus 4.6",
      ],
      customAdapterCommand: claudeCmd)
    let launcher: HarnessAdapterLauncher = { kind in
      kind == .claude ? claudeAdapter : codexAdapter
    }

    let hub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(workspaceId: ws, kind: .claude, launcher: launcher))
    }
    let child = try openReadyChild(in: hub, kind: .claude)

    runtime.invalidateAdapterConfiguration(
      for: .claude, scope: .workspace(ws, affectsFront: true, commands: .matching(claudeCmd)))
    let claudeSource = runtime.probeSource(for: .claude, workspaceId: ws)
    HarnessEngineTestSupport.awaitMainVoid {
      await hub.rootSession.releaseConnection(exited: false)
    }
    XCTAssertEqual(hub.rootSession.process, .none)
    XCTAssertEqual(child.process, .ready)

    let sonnet = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [.init(value: "default", name: "Default", description: "Sonnet 4.6")])
    runtime.hubRegistry.commitModelCache(
      kind: .claude, choice: sonnet, origin: .acp, source: claudeSource)
    XCTAssertEqual(
      runtime.hubRegistry.launchModelHints(for: claudeSource, hub: hub),
      HarnessQuotaModelHints(claudeDefaultDescription: "Sonnet 4.6"))

    let crossHub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(workspaceId: ws, kind: .codex, launcher: launcher))
    }
    _ = try openReadyChild(in: crossHub, kind: .claude)
    runtime.invalidateAdapterConfiguration(
      for: .claude, scope: .workspace(ws, affectsFront: true, commands: .matching(claudeCmd)))
    let crossSnapshot = runtime.modelCatalog(
      settings: runtime.effectiveSettingsForWorkspace(ws), workspaceId: ws, currentHub: crossHub)
    XCTAssertEqual(crossSnapshot.entry(for: .claude).optionSource, .none)
  }

  func testDelayedProbeFinishDoesNotRevertNewerModelAndEffortCaches() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let (wsA, wsB) = (UUID(), UUID())
    let cmd = "shared-codex-delayed"
    let sourceA = runtime.probeSource(for: .codex, workspaceId: wsA, customAdapterCommand: cmd)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: wsB, customAdapterCommand: cmd)

    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    let oldChoice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-old",
      options: [.init(value: "gpt-old", name: "Old")])
    let newChoice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-new",
      options: [.init(value: "gpt-new", name: "New")])
    provider.outcomes.set([
      .codex: .fetched(
        choice: oldChoice, origin: .acp,
        efforts: ["gpt-old": .init(options: [.init(value: "low", detail: nil)], recommended: "low")]
      )
    ])

    let delayedTask = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: sourceB, condition: .always)
    }
    pumpMain(until: { gate.hasEntered })

    runtime.hubRegistry.recordSessionModelChoice(newChoice, from: sourceA, validity: .all)
    runtime.effortCatalog.recordFetched(
      ["gpt-new": .init(options: [.init(value: "high", detail: nil)], recommended: "high")],
      for: .codex, startedAt: .now, source: sourceA, validity: .all)

    gate.release()
    _ = try HarnessEngineTestSupport.awaitMain { await delayedTask.value }

    XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceB), newChoice)
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(for: sourceB)["gpt-new"]?.recommended, "high")
    XCTAssertNil(runtime.effortCatalog.fetchedCandidates(for: sourceB)["gpt-old"])
  }
}
