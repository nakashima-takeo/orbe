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
    var otherOverride = SettingsLayer()
    otherOverride[SettingKeys.harnessAdapterCommandCodex] = "background-old-adapter"
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(
        name: "other", rootPath: otherDir.path, activeTab: 0, tabs: [],
        settingsOverride: otherOverride),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let gate = AsyncGate()
    let frontGate = AsyncGate()
    defer {
      gate.release()
      frontGate.release()
    }
    provider.gates.set([gate, frontGate])
    let probeStore = wc.harnessRuntime.modelProbeStore
    let task = Task { @MainActor in
      await probeStore.fetchModels(
        for: .codex, customAdapterCommand: .some("background-old-adapter"),
        workspaceId: wc.workspaces[1].id, condition: .always)
    }
    pumpMain(until: { gate.hasEntered })
    let frontTask = Task { @MainActor in
      await probeStore.fetchModels(
        for: .codex, customAdapterCommand: .some(nil),
        workspaceId: wc.workspaces[0].id, condition: .always)
    }
    pumpMain(until: { frontGate.hasEntered })

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .workspace, target: wc.workspaces[1])
    pumpMain(until: { gate.wasCancelled })

    XCTAssertTrue(gate.wasCancelled)
    XCTAssertFalse(frontGate.wasCancelled)
    let bgSource = wc.harnessRuntime.probeSource(
      for: .codex, workspaceId: wc.workspaces[1].id, customAdapterCommand: "background-old-adapter")
    XCTAssertEqual(probeStore.status(for: bgSource), .idle)
    XCTAssertEqual(probeStore.status(for: .codex), .fetching)
    _ = try Support.awaitMain { await task.value }
    frontGate.release()
    _ = try Support.awaitMain { await frontTask.value }
    XCTAssertNil(wc.harnessHubRegistry.cachedModelChoice(for: .codex, validFor: bgSource))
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

  func testDraftEffortPopoverReloadsAfterCommandChangeInvalidatesFirst() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let commands = HarnessAgyConversationCommands()
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = commands.first
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer { wc.session.finalizeHarnessForTermination() }
    let tab = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root)?.tab)
    let body = try XCTUnwrap(tab.harnessBody)
    body.updateFreshDraft { $0.select(kind: .agy, model: "gemini-y") }
    let firstGate = AsyncGate()
    let secondGate = AsyncGate()
    defer {
      firstGate.release()
      secondGate.release()
    }
    models.gates.set([firstGate, secondGate])
    models.outcomes.set([
      .agy: .fetched(
        choice: .init(
          configId: "model", currentValue: "", options: [.init(value: "gemini-y", name: "gemini-y")]
        ),
        origin: .cliModels,
        efforts: [
          "gemini-y": .init(options: [.init(value: "high", detail: nil)], recommended: nil)
        ])
    ])
    wc.showHarnessEffortPalette(for: tab)
    let palette = try XCTUnwrap(wc.model.harnessEffortPalette)
    pumpMain(until: { firstGate.hasEntered })

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, commands.second), scope: .global)
    pumpMain(until: { firstGate.wasCancelled && secondGate.hasEntered })
    secondGate.release()
    pumpMain(
      until: { palette.content.rows.compactMap(\.value) == ["high"] },
      "コマンド変更後の再取得が打ち切られずに完了する")
    XCTAssertEqual(models.calls.get().map(\.command), [commands.first, commands.second])
  }

  func testInstallationReplacementInvalidatesClaudeCacheBeforeReconcileAndPolicyChange() throws {
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let pathDir = TestScratch.caseDir.appendingPathComponent(
      "install-order-path", isDirectory: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    let claudeBody =
      "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style claude \"$@\"\n"
    _ = try AdapterSupport.makeExecutable(
      in: pathDir, name: HarnessAgentKind.claude.pathExecutable, body: claudeBody)
    AdapterSupport.useShellPath("\(pathDir.path):/usr/bin:/bin")
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandCodex] = fakeACPCommand(cliStyle: "codex")
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let runtime = wc.harnessRuntime
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.claude, "default"), Support.fake(.codex, "fake-small"),
    ])
    try runtime.configStore.setPoolReserved(true, kind: .claude, poolId: "seven_day_opus")
    let source = runtime.probeSource(for: .claude, workspaceId: wc.current.id)
    let opusChoice = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [.init(value: "default", name: "Default", description: "Opus 4.6")])
    runtime.hubRegistry.recordSessionModelChoice(opusChoice, from: source)
    let tab = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root)?.tab)
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
    XCTAssertEqual(body.draftConfig?.kind, .codex, "前提: Opus キャッシュにより自動選択は codex へ退避")
    let beforeGen = runtime.adapterConfiguration.installationGeneration(for: .claude)

    var observedGenOnPolicyChange: UInt64?
    var observedHintsOnPolicyChange: HarnessQuotaModelHints?
    let previousHandler = runtime.onFallbackPolicyChanged
    runtime.onFallbackPolicyChanged = { reason in
      if case .adapterConfiguration = reason {
        observedGenOnPolicyChange = runtime.adapterConfiguration.installationGeneration(
          for: .claude)
        observedHintsOnPolicyChange = wc.harnessQuotaModelHints(for: tab)
      }
      previousHandler?(reason)
    }
    _ = runtime.adapterCoordinator.onAvailabilityChange?(
      .init(kinds: [.claude], replacedInstallation: true))
    XCTAssertEqual(observedGenOnPolicyChange, beforeGen + 1)
    XCTAssertEqual(observedHintsOnPolicyChange, .empty)
    XCTAssertEqual(body.draftConfig?.kind, .claude, "reconcile 前にキャッシュ失効し自動選択が claude に戻る")
    XCTAssertEqual(body.connectFailure, nil)
    XCTAssertEqual(stream.fallbackPolicy.modelHints(), .empty)
  }

  func testWindowControllerQuotaModelHintsPrefersVerifiedChoiceForOtherAndClaudeParents() throws {
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      fakeACPCommand(cliStyle: "claude")
      + " --add-model default --default-model-description Sonnet"
    global[SettingKeys.harnessAdapterCommandCodex] = fakeACPCommand(cliStyle: "codex")
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!say 開始"))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    pumpMain(until: {
      guard case .live(let hub) = tab.harnessBody?.binding else { return false }
      return Support.outcomeCount(in: hub) >= 1
    })
    guard case .live(let hub) = tab.harnessBody?.binding else { return XCTFail(".live でない") }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    world.install(on: hub)
    world.exhaust(.claude)
    hub.submitHuman("!say 待機")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(hub) })
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [.init(value: "default", name: "Default", description: "Opus 4.6")])
    hub.recordModelChoice(
      opus, from: wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.current.id),
      isRecoveryVerification: true)
    XCTAssertEqual(
      wc.harnessQuotaModelHints(for: tab), .init(claudeDefaultDescription: "Opus 4.6"))
    world.recover(.claude)
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 2)
    let switched = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-small"), origin: .manual)
    }
    guard case .switched = switched else { return XCTFail("codex への切替") }
    let otherOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!say 競合"))
    let otherTab = try XCTUnwrap(wc.session.controlResolveTab(otherOpened.tabId))
    pumpMain(until: {
      guard case .live(let otherHub) = otherTab.harnessBody?.binding else { return false }
      return Support.outcomeCount(in: otherHub) >= 1
    })
    world.chain = [Support.fake(.codex, "fake-small")]
    world.exhaust(.codex)
    hub.submitHuman("!say codex 待機")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(hub) })
    hub.recordModelChoice(
      opus, from: wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.current.id),
      isRecoveryVerification: true)
    XCTAssertEqual(
      wc.harnessQuotaModelHints(for: tab), .init(claudeDefaultDescription: "Opus 4.6"))
  }
}
