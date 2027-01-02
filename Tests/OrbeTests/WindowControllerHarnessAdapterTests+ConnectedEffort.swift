import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  private func openAttachedLiveTab(
    in wc: WindowController, kind: HarnessAgentKind, model: String
  ) throws -> (tab: WorkspaceTab, hub: HarnessHub) {
    let tab = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root)?.tab)
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: tab.harnessBody?.conversationId.uuidString,
          cwd: self.repo.root, workspaceId: wc.current.id, kind: kind, model: model,
          launcher: wc.session.makeHarnessAdapterLauncher(for: wc.current)))
    }
    tab.harnessBody?.attachHub(hub)
    return (tab, hub)
  }

  func testConnectedAgyEffortPaletteDefaultEditorAndPruneAfterGlobalChangeInSingleWorkspace()
    throws
  {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let cmdA =
      fakeACPCommand(cliStyle: "agy")
      + " --add-model gemini-pro --cli-effort low"
      + " --efforts-json"
      + " '{\"fake-small\":{\"values\":[\"low\",\"high\"]},\"gemini-pro\":{\"values\":[\"low\",\"high\"]}}'"
    let cmdB = fakeACPCommand(cliStyle: "agy") + " --add-model gemini-next"
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = cmdA
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let runtime = wc.harnessRuntime
    let initialSource = runtime.probeSource(
      for: .agy, workspaceId: wc.current.id, cwd: repo.root)
    runtime.effortCatalog.recordFetched(
      [
        "gemini-pro": .init(
          options: [.init(value: "low", detail: nil), .init(value: "high", detail: nil)],
          recommended: "high", isFetched: true)
      ],
      for: .agy, startedAt: .now, source: initialSource)
    let (tab, hub) = try openAttachedLiveTab(in: wc, kind: .agy, model: "gemini-pro")
    let connSource = try XCTUnwrap(hub.rootSession.connection?.probeSource)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, cmdB), scope: .global)

    try assertConnectedAgyPalettesAfterGlobalChange(
      wc: wc, tab: tab, hub: hub, models: models, connSource: connSource)
  }

  private func assertConnectedAgyPalettesAfterGlobalChange(
    wc: WindowController, tab: WorkspaceTab, hub: HarnessHub,
    models: StubHarnessModelProbeProvider, connSource: HarnessProbeSource
  ) throws {
    let runtime = wc.harnessRuntime
    let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
    let baseEfforts = try XCTUnwrap(stream.efforts)
    let effortTarget = HarnessEffortPaletteTarget.live(
      stream: stream, hub: hub, efforts: baseEfforts)
    XCTAssertEqual(effortTarget.readState()?.recommended, "high")
    XCTAssertEqual(effortTarget.readState()?.openingEffort, "low")

    models.calls.set([])
    models.outcomes.set([.agy: .unavailable("probe unavailable")])
    stream.openModelPalette()
    let modelPalette = try XCTUnwrap(wc.model.harnessModelPalette)
    let row = try XCTUnwrap(
      modelPalette.content.rows.first { $0.id == "agy/option/gemini-pro" })
    XCTAssertNotNil(modelPalette.defaultEffort(of: row))
    let liveEfforts = try XCTUnwrap(modelPalette.target.efforts)
    let editor = HarnessDefaultEffortEditor(
      kind: .agy, model: "gemini-pro", source: liveEfforts, localization: wc.localization)
    let expectedCLISetting = wc.localization.format(.harnessEffortCLISetting, "low")
    pumpMain(until: { editor.content.rows.first?.note == expectedCLISetting })
    XCTAssertNil(editor.content.notice)
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["low", "high"])
    XCTAssertEqual(editor.content.rows.first?.note, expectedCLISetting)
    XCTAssertTrue(models.calls.get().isEmpty)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, nil), scope: .global)
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["low", "high"])

    Support.awaitMainVoid {
      await wc.harnessHubRegistry.shutdown(conversationId: hub.conversationId)
    }
    XCTAssertNil(runtime.effortCatalog.connectedCandidates(for: connSource, model: "gemini-pro"))
    XCTAssertTrue(runtime.effortCatalog.recommendedEfforts(forConnected: connSource).isEmpty)
  }

  func testConnectedCodexRecommendedFallbackAndUnsupportedEffortModelAfterGlobalChange() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let codexCmdA =
      fakeACPCommand(cliStyle: "codex")
      + " --add-model gpt-5"
      + " --efforts-json '{\"gpt-5\":{\"values\":[\"low\",\"high\"]}}'"
    let claudeCmdA = fakeACPCommand(cliStyle: "claude") + " --add-model no-effort"
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandCodex] = codexCmdA
    global[SettingKeys.harnessAdapterCommandClaude] = claudeCmdA
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let runtime = wc.harnessRuntime
    let (_, codexHub) = try openAttachedLiveTab(in: wc, kind: .codex, model: "gpt-5")
    let (claudeTab, claudeHub) = try openAttachedLiveTab(
      in: wc, kind: .claude, model: "no-effort")
    let codexConnSource = try XCTUnwrap(codexHub.rootSession.connection?.probeSource)
    runtime.effortCatalog.recordFetched(
      [
        "gpt-5": .init(
          options: [.init(value: "low", detail: nil), .init(value: "high", detail: nil)],
          recommended: "high", isFetched: true)
      ],
      for: .codex, startedAt: .now, source: codexConnSource)

    wc.session.applySetting(
      SettingChange(
        SettingKeys.harnessAdapterCommandCodex,
        fakeACPCommand(cliStyle: "codex") + " --add-model gpt-next"),
      scope: .global)
    wc.session.applySetting(
      SettingChange(
        SettingKeys.harnessAdapterCommandClaude,
        fakeACPCommand(cliStyle: "claude") + " --add-model next"),
      scope: .global)

    XCTAssertEqual(
      runtime.effortCatalog.recommendedEfforts(forConnected: codexConnSource), ["gpt-5": "high"])
    let claudeStream = try XCTUnwrap(wc.harnessHost(of: claudeTab)?.streamModel)
    let claudeTarget = HarnessModelPaletteTarget.live(
      stream: claudeStream, hub: claudeHub, runtime: runtime,
      settings: { wc.session.harnessTabSettings(for: claudeTab) }, openAdapterSettings: { _ in })
    XCTAssertNil(claudeTarget.efforts?.current(kind: .claude, model: "no-effort"))

    Support.awaitMainVoid {
      await wc.harnessHubRegistry.shutdown(conversationId: codexHub.conversationId)
      await wc.harnessHubRegistry.shutdown(conversationId: claudeHub.conversationId)
    }
    XCTAssertTrue(runtime.effortCatalog.recommendedEfforts(forConnected: codexConnSource).isEmpty)
  }

  func testManagedInstallationUpdatePreservesConnectedEffortEditingRecommendationsAndPrunes() throws
  {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let runtime = wc.harnessRuntime
    let claudeAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: [
        "--cli-style", "claude", "--add-model", "fake-small",
        "--efforts-json", "{\"fake-small\":{\"values\":[\"low\",\"high\"]}}",
      ])
    let noEffortClaudeAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: ["--cli-style", "claude", "--add-model", "no-effort"])
    let codexAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: [
        "--cli-style", "codex", "--add-model", "gpt-5",
        "--efforts-json", "{\"gpt-5\":{\"values\":[\"low\",\"high\"]}}",
      ])
    let (claudeTab, claudeHub) = try openManagedLiveTab(
      in: wc, kind: .claude, model: "fake-small", adapter: claudeAdapter)
    let (noEffortTab, noEffortHub) = try openManagedLiveTab(
      in: wc, kind: .claude, model: "no-effort", adapter: noEffortClaudeAdapter)
    let (_, codexHub) = try openManagedLiveTab(
      in: wc, kind: .codex, model: "gpt-5", adapter: codexAdapter)
    let claudeConnSource = try XCTUnwrap(claudeHub.rootSession.connection?.probeSource)
    let codexConnSource = try XCTUnwrap(codexHub.rootSession.connection?.probeSource)
    runtime.effortCatalog.recordFetched(
      [
        "fake-small": .init(
          options: [.init(value: "low", detail: nil), .init(value: "high", detail: nil)],
          recommended: "high", isFetched: true)
      ],
      for: .claude, startedAt: .now, source: claudeConnSource)
    runtime.effortCatalog.recordFetched(
      [
        "gpt-5": .init(
          options: [.init(value: "low", detail: nil), .init(value: "high", detail: nil)],
          recommended: "high", isFetched: true)
      ],
      for: .codex, startedAt: .now, source: codexConnSource)

    runtime.invalidateAdapterConfiguration(for: .claude, scope: .installation)
    runtime.invalidateAdapterConfiguration(for: .codex, scope: .installation)
    try assertManagedConnectedEffortPreservedAfterInstall(
      wc: wc, claude: .init(tab: claudeTab, hub: claudeHub, source: claudeConnSource),
      noEffort: (noEffortTab, noEffortHub), codex: (codexHub, codexConnSource), models: models)
  }

  private struct ConnectedEffortTab {
    let tab: WorkspaceTab
    let hub: HarnessHub
    let source: HarnessProbeSource
  }

  private func openManagedLiveTab(
    in wc: WindowController, kind: HarnessAgentKind, model: String, adapter: HarnessAdapterCommand
  ) throws -> (tab: WorkspaceTab, hub: HarnessHub) {
    let tab = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root)?.tab)
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: tab.harnessBody?.conversationId.uuidString,
          cwd: self.repo.root, workspaceId: wc.current.id, kind: kind, model: model,
          launcher: { _ in adapter }))
    }
    tab.harnessBody?.attachHub(hub)
    return (tab, hub)
  }

  private func assertManagedConnectedEffortPreservedAfterInstall(
    wc: WindowController,
    claude: ConnectedEffortTab,
    noEffort: (tab: WorkspaceTab, hub: HarnessHub),
    codex: (hub: HarnessHub, source: HarnessProbeSource),
    models: StubHarnessModelProbeProvider
  ) throws {
    let runtime = wc.harnessRuntime
    let stream = try XCTUnwrap(wc.harnessHost(of: claude.tab)?.streamModel)
    let baseEfforts = try XCTUnwrap(stream.efforts)
    let effortTarget = HarnessEffortPaletteTarget.live(
      stream: stream, hub: claude.hub, efforts: baseEfforts)
    let modelTarget = HarnessModelPaletteTarget.live(
      stream: stream, hub: claude.hub, runtime: runtime,
      settings: { wc.session.harnessTabSettings(for: claude.tab) }, openAdapterSettings: { _ in })
    XCTAssertNil(modelTarget.efforts?.probeSource(.claude))
    XCTAssertEqual(effortTarget.readState()?.recommended, "high")
    XCTAssertEqual(
      runtime.effortCatalog.recommendedEfforts(forConnected: codex.source), ["gpt-5": "high"])

    let newGenClaude = runtime.probeSource(for: .claude, workspaceId: wc.current.id)
    XCTAssertEqual(newGenClaude.installationGeneration, 1)
    XCTAssertNil(runtime.effortCatalog.candidates(for: newGenClaude, model: "fake-small"))
    XCTAssertTrue(runtime.effortCatalog.recommendedEfforts(for: newGenClaude).isEmpty)

    models.calls.set([])
    models.cliEffortCalls.set([])
    models.cliEfforts.set(["fake-small": "low"])
    let liveEfforts = try XCTUnwrap(modelTarget.efforts)
    XCTAssertNotNil(liveEfforts.current(kind: .claude, model: "fake-small"))
    let editor = HarnessDefaultEffortEditor(
      kind: .claude, model: "fake-small", source: liveEfforts, localization: wc.localization)
    XCTAssertNil(editor.content.notice)
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["low", "high"])
    XCTAssertEqual(
      editor.content.rows.last?.note, wc.localization.string(.harnessEffortRecommended))
    XCTAssertTrue(models.calls.get().isEmpty)
    XCTAssertTrue(models.cliEffortCalls.get().isEmpty)

    let noEffortStream = try XCTUnwrap(wc.harnessHost(of: noEffort.tab)?.streamModel)
    let noEffortTarget = HarnessModelPaletteTarget.live(
      stream: noEffortStream, hub: noEffort.hub, runtime: runtime,
      settings: { wc.session.harnessTabSettings(for: noEffort.tab) },
      openAdapterSettings: { _ in })
    XCTAssertNil(noEffortTarget.efforts?.current(kind: .claude, model: "no-effort"))

    Support.awaitMainVoid {
      await wc.harnessHubRegistry.shutdown(conversationId: claude.hub.conversationId)
      await wc.harnessHubRegistry.shutdown(conversationId: noEffort.hub.conversationId)
      await wc.harnessHubRegistry.shutdown(conversationId: codex.hub.conversationId)
    }
    XCTAssertNil(runtime.effortCatalog.connectedCandidates(for: claude.source, model: "fake-small"))
    XCTAssertTrue(runtime.effortCatalog.recommendedEfforts(forConnected: codex.source).isEmpty)
  }
}
