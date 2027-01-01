import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testApplySettingCustomCommandClearsCoordinatorErrorForTargetKindOnly() throws {
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-err-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "other", rootPath: otherDir.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let coord = wc.harnessAdapterCoordinator
    var milestones = 0
    coord.onMilestoneChange = { milestones += 1 }
    let seedErrors: ([HarnessAgentKind: HarnessAdapterError]) -> Void = { errors in
      coord.applyPreviewState(errorByKind: errors)
      milestones = 0
    }

    seedErrors([.claude: .httpError(statusCode: 500), .codex: .httpError(statusCode: 502)])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .global)
    XCTAssertNil(coord.errorByKind[.claude], "カスタムコマンド保存で対象 CLI の操作エラーをクリア")
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502), "他 CLI に干渉しない")
    XCTAssertEqual(milestones, 1, "clearError はエラー存在時に 1 回だけ onMilestoneChange を発火")

    coord.clearError(for: .claude)
    XCTAssertEqual(milestones, 1, "clearError はエラー不在時に onMilestoneChange を発火しない")

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessFallbackThreshold, .percent90), scope: .global)
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502), "切替条件の変更では非クリア")
    XCTAssertEqual(milestones, 1, "切替条件の変更では onMilestoneChange 非発火")

    seedErrors([.claude: .httpError(statusCode: 500)])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, nil), scope: .global)
    XCTAssertNil(coord.errorByKind[.claude], "カスタムコマンド解除でも操作エラーをクリア")
    XCTAssertEqual(milestones, 1)

    seedErrors([.claude: .httpError(statusCode: 503)])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[1])
    XCTAssertEqual(
      coord.errorByKind[.claude], .httpError(statusCode: 503),
      "非アクティブ workspace 対象の変更ではアクティブ面の操作エラーを消さない")
    XCTAssertEqual(milestones, 0)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[0])
    XCTAssertNil(coord.errorByKind[.claude], "アクティブ workspace 対象の保存で操作エラーをクリア")
    XCTAssertEqual(milestones, 1)
  }

  func testInactiveWorkspaceCustomCommandChangeCancelsRunningModelProbe() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-probe-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "other", rootPath: otherDir.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let gate = AsyncGate()
    provider.gates.set([gate])
    let probeStore = wc.harnessRuntime.modelProbeStore
    let task = Task { @MainActor in
      await probeStore.fetchModels(
        for: .codex, customAdapterCommand: .some("background-old-adapter"), condition: .always)
    }
    pumpMain(until: { gate.hasEntered })

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .workspace, target: wc.workspaces[1])
    pumpMain(until: { gate.wasCancelled })

    XCTAssertTrue(gate.wasCancelled)
    XCTAssertEqual(probeStore.status(for: .codex), .idle)
    _ = try Support.awaitMain { await task.value }
    XCTAssertNil(wc.harnessHubRegistry.cachedModelChoice(for: .codex))
  }

  func testWorkspacePickerOffersFetchDuringAndAfterAnotherWorkspaceConversation() throws {
    HarnessModelProbeProviderFactory.makeOverride = { StubHarnessModelProbeProvider() }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let commands = HarnessAgyConversationCommands()
    let workspaces = [commands.first, commands.second].map { command in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = command
      return WorkspaceState(
        name: command, rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: settings)
    }
    let wc = try restoreWorkspaces(workspaces)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    _ = try commands.open(in: wc.harnessRuntime, workspace: wc.current.id)
    wc.session.switchWorkspace(to: 1)
    for closed in [false, true] {
      if closed { Support.shutdownAll(wc.harnessHubRegistry) }
      let render = try openAgyPicker(wc)
      let fetch = L10n.string(.harnessModelPopoverFetchModels, .ja)
      XCTAssertTrue(render.rows.contains { $0.label == fetch && $0.enabled })
      wc.dismissPalette()
    }
  }

  private func openAgyPicker(_ wc: WindowController) throws -> PaletteModel {
    wc.openHarnessFallbackSettings()
    let render = try XCTUnwrap(wc.model.settingsPalette?.render)
    let add = L10n.string(.settingsHarnessFallbackAdd, .ja)
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label == add })
    render.onActivate()
    render.query = "agy"
    render.onQueryChange()
    return render
  }

  func testWorkspacePickerOffersTheCurrentCommandAfterAnotherWorkspaceFetchedModels() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let workspaces = try ["a", "b"].map { name in
      try AdapterSupport.makeExecutable(in: TestScratch.caseDir, name: name)
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = "\(name) acp"
      return WorkspaceState(
        name: name, rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: settings)
    }
    let wc = try restoreWorkspaces(workspaces)
    defer { wc.session.finalizeHarnessForTermination() }
    ShellPATH.shared = FixedShellPATH(TestScratch.caseDir.path)
    let runtime = wc.harnessRuntime
    func offer(_ model: String) {
      models.outcomes.set([
        .agy: .fetched(
          choice: .init(
            configId: "model", currentValue: "", options: [.init(value: model, name: model)]),
          origin: .cliModels)
      ])
    }
    offer("x")
    let first = runtime.probeSource(for: .agy, workspaceId: wc.current.id)
    let response = try Support.awaitMain {
      await runtime.probeModels(from: first, condition: .always)
    }
    XCTAssertNil(response.result.failureReason)
    wc.session.switchWorkspace(to: 1)
    let id = wc.current.id
    let settings = runtime.effectiveSettingsForWorkspace(id)
    let catalog = runtime.modelCatalog(settings: settings, workspaceId: id)
    XCTAssertEqual(catalog.entry(for: .agy).options, [])
    let render = try openAgyPicker(wc)
    let fetch = L10n.string(.harnessModelPopoverFetchModels, .ja)
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label == fetch })
    offer("y")
    render.onActivate()
    pumpMain(until: { render.rows.contains { $0.label == "y" } })
    let updated = runtime.modelCatalog(
      settings: settings, workspaceId: id, adapterStatuses: catalog.adapterStatuses)
    XCTAssertEqual(updated.entry(for: .agy).options.map(\.value), ["y"])
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label == "y" })
    render.onActivate()
    XCTAssertEqual(runtime.configStore.snapshot().fallback.globalChain.map(\.model), ["y"])
    XCTAssertEqual(models.calls.get().map(\.command), ["a acp", "b acp"])
  }
}
