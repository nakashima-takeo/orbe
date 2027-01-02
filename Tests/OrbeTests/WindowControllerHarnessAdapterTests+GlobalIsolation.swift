import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  private struct GlobalIsolationFixture {
    let wc: WindowController
    let dirB: URL
    let claudeCmd: String
    let agyCmd: String
    let wsBCodexCmd: String
    let models: StubHarnessModelProbeProvider
    let usage: StubHarnessUsageProvider

    var runtime: HarnessRuntime { wc.harnessRuntime }
    var wsA: Workspace { wc.workspaces[0] }
    var wsB: Workspace { wc.workspaces[1] }
  }

  private func makeGlobalIsolationFixture() throws -> GlobalIsolationFixture {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let usage = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { usage }
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-global-iso-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    let claudeCmd =
      fakeACPCommand(cliStyle: "claude")
      + " --add-model default --default-model-description Sonnet"
    let agyBin = TestScratch.caseDir.appendingPathComponent("agy-iso-bin", isDirectory: true)
    let agyExec = try AdapterSupport.makeExecutable(
      in: agyBin, name: "agy",
      body: "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy \"$@\"\n")
    let agyCmd = "\(ShellWord.quoted(agyExec.path)) acp"
    let wsBCodexCmd = fakeACPCommand(cliStyle: "codex") + " --tag ws-b"

    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = claudeCmd
    global[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.harnessAdapterCommandClaude] = claudeCmd
    wsBOverride[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    wsBOverride[SettingKeys.harnessAdapterCommandCodex] = wsBCodexCmd

    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "a", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(
          name: "b", rootPath: dirB.path, activeTab: 0, tabs: [], settingsOverride: wsBOverride),
      ], global: global)
    pumpMain(until: { wc.harnessRuntime.usageStore.canRefreshManually })
    return GlobalIsolationFixture(
      wc: wc, dirB: dirB, claudeCmd: claudeCmd, agyCmd: agyCmd, wsBCodexCmd: wsBCodexCmd,
      models: models, usage: usage)
  }

  private func openWaitingClaudeHub(
    in fixture: GlobalIsolationFixture, workspace: Workspace, cwd: String
  ) throws -> HarnessHub {
    let hub = try Support.awaitMain {
      try await fixture.wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          cwd: cwd, workspaceId: workspace.id, kind: .claude,
          launcher: fixture.wc.session.makeHarnessAdapterLauncher(for: workspace)))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    world.install(on: hub)
    world.exhaust(.claude)
    hub.submitHuman("!say 待機")
    return hub
  }

  private func seedConversationChoiceAndEffort(
    in fixture: GlobalIsolationFixture, for source: HarnessProbeSource
  ) -> HarnessModelChoice {
    let convChoice = HarnessModelChoice(
      configId: "model", currentValue: "reported-m",
      options: [.init(value: "reported-m", name: "Reported")])
    fixture.wc.harnessHubRegistry.recordSessionModelChoice(convChoice, from: source)
    let reportedEffort = HarnessReportedEffort([
      HarnessACPConfigOption(
        id: "effort", name: "Effort", category: "thought_level", currentValue: "medium",
        options: [.init(value: "low", name: "Low"), .init(value: "medium", name: "Medium")])
    ])
    fixture.runtime.effortCatalog.record(
      .reported(
        kind: .claude, model: "reported-m", effort: reportedEffort,
        connectedAt: .now, source: source))
    return convChoice
  }

  func testGlobalAdapterCommandChangeIsolatesWorkspaceOverriddenHubsCachesAndDrafts() throws {
    let fixture = try makeGlobalIsolationFixture()
    defer {
      Support.shutdownAll(fixture.wc.harnessHubRegistry)
      fixture.wc.session.finalizeHarnessForTermination()
    }
    let hubA = try openWaitingClaudeHub(in: fixture, workspace: fixture.wsA, cwd: repo.root)
    let hubB = try openWaitingClaudeHub(in: fixture, workspace: fixture.wsB, cwd: fixture.dirB.path)
    pumpMain(until: {
      HarnessAutoFallbackProbe.isWaitingRecovery(hubA)
        && HarnessAutoFallbackProbe.isWaitingRecovery(hubB)
    })

    let sourceA = fixture.runtime.probeSource(for: .claude, workspaceId: fixture.wsA.id)
    let sourceB = fixture.runtime.probeSource(for: .claude, workspaceId: fixture.wsB.id)
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [.init(value: "default", name: "Default", description: "Opus 4.6")])
    hubA.recordModelChoice(opus, from: sourceA, isRecoveryVerification: true)
    hubB.recordModelChoice(opus, from: sourceB, isRecoveryVerification: true)
    let waitGenB = hubB.rootSession.recoveryWait?.generation
    let convChoice = seedConversationChoiceAndEffort(in: fixture, for: sourceB)

    let draftA = try XCTUnwrap(
      fixture.wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root)?.tab)
    let draftB = try XCTUnwrap(
      fixture.wc.session.openHarnessTab(workspaceIndex: 1, cwd: fixture.dirB.path)?.tab)
    let draftBPolicyBefore = draftB.harnessBody?.draftConfig?.approvalPolicy
    fixture.wsB.settingsOverride?[SettingKeys.harnessApprovalPolicy] =
      draftBPolicyBefore == .never ? .auto : .never

    let globalCodex = fakeACPCommand(cliStyle: "codex") + " --tag global"
    let nextClaude = fakeACPCommand(cliStyle: "claude") + " --add-model next"
    fixture.wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, nextClaude), scope: .global)
    fixture.wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, globalCodex), scope: .global)

    let config = fixture.runtime.adapterConfiguration
    XCTAssertEqual(config.globalGeneration(for: .claude), 0)
    XCTAssertEqual(
      [fixture.wsA.id, nil, fixture.wsB.id].map {
        config.workspaceGeneration(for: .claude, workspaceId: $0)
      }, [1, 1, 0])
    XCTAssertNil(hubA.verifiedModelChoice(for: .claude))
    XCTAssertEqual(hubA.adapterConfigurationGenerations[.claude] ?? 0, 1)
    XCTAssertEqual(hubB.verifiedModelChoice(for: .claude, validFor: sourceB), opus)
    XCTAssertEqual(hubB.rootSession.recoveryWait?.generation, waitGenB)
    XCTAssertEqual(hubB.adapterConfigurationGenerations[.claude] ?? 0, 0)
    XCTAssertEqual(
      fixture.wc.harnessHubRegistry.cachedModelChoice(for: .claude, validFor: sourceB), convChoice)
    XCTAssertEqual(
      fixture.runtime.effortCatalog.candidates(for: sourceB, model: "reported-m")?
        .options.map(\.value), ["low", "medium"])
    XCTAssertEqual(
      draftA.harnessBody?.draftEnvironment?.adapterStatuses[.codex]?.customCommand, globalCodex)
    XCTAssertEqual(
      draftB.harnessBody?.draftEnvironment?.adapterStatuses[.codex]?.customCommand,
      fixture.wsBCodexCmd)
    XCTAssertEqual(draftB.harnessBody?.draftConfig?.approvalPolicy, draftBPolicyBefore)
  }

  func testGlobalAdapterCommandChangeIsolatesWorkspaceOverriddenModelProbes() throws {
    let fixture = try makeGlobalIsolationFixture()
    defer {
      Support.shutdownAll(fixture.wc.harnessHubRegistry)
      fixture.wc.session.finalizeHarnessForTermination()
    }
    let runtime = fixture.runtime
    let sourceA = runtime.probeSource(for: .claude, workspaceId: fixture.wsA.id)
    let sourceB = runtime.probeSource(for: .claude, workspaceId: fixture.wsB.id)
    let unscoped = runtime.probeSource(
      for: .claude, workspaceId: nil, customAdapterCommand: fixture.claudeCmd)

    let probeGate = AsyncGate()
    defer { probeGate.release() }
    let probed = HarnessModelChoice(
      configId: "model", currentValue: "probed-m",
      options: [.init(value: "probed-m", name: "Probed")])
    let probedEfforts: [String: HarnessEffortCandidates] = [
      "probed-m": .init(
        options: [.init(value: "high", detail: nil)], recommended: "high", isFetched: true)
    ]
    fixture.models.gates.set([probeGate])
    fixture.models.outcomes.set([
      .claude: .fetched(choice: probed, origin: .acp, efforts: probedEfforts)
    ])
    let probeA = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: sourceA, condition: .always)
    }
    let probeB = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: sourceB, condition: .always)
    }
    let probeUnscoped = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: unscoped, condition: .always)
    }
    pumpMain(until: { probeGate.hasEntered })

    fixture.wc.session.applySetting(
      SettingChange(
        SettingKeys.harnessAdapterCommandClaude,
        fakeACPCommand(cliStyle: "claude") + " --add-model next"),
      scope: .global)
    XCTAssertFalse(probeGate.wasCancelled)

    probeGate.release()
    let wsAOld = runtime.probeSource(
      for: .claude, workspaceId: fixture.wsA.id, customAdapterCommand: fixture.claudeCmd)
    let unscopedOld = runtime.probeSource(
      for: .claude, workspaceId: nil, customAdapterCommand: fixture.claudeCmd)
    XCTAssertEqual(
      try Support.awaitMain { await probeA.value }.validated(for: wsAOld), .invalidated)
    XCTAssertEqual(
      try Support.awaitMain { await probeUnscoped.value }.validated(for: unscopedOld), .invalidated)
    XCTAssertEqual(
      try Support.awaitMain { await probeB.value }.validated(
        for: runtime.probeSource(for: .claude, workspaceId: fixture.wsB.id)),
      .fetched(probed, origin: .acp, efforts: probedEfforts))
    XCTAssertTrue(runtime.effortCatalog.fetchedCandidates(for: wsAOld).isEmpty)
    XCTAssertTrue(runtime.effortCatalog.fetchedCandidates(for: unscopedOld).isEmpty)
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(
        for: runtime.probeSource(for: .claude, workspaceId: fixture.wsB.id)
      )["probed-m"]?.recommended, "high")
  }

  private func startAgyVerifications(
    in fixture: GlobalIsolationFixture, gates: [AsyncGate]
  ) throws -> [Task<HarnessAgyExhaustionVerification, Never>] {
    let runtime = fixture.runtime
    let agyAdapter = try runtime.adapterResolver.resolveCommand(
      for: .agy, customCommand: fixture.agyCmd, path: runtime.adapterResolver.pathProvider())
    let agyUsage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: agyAdapter))
    fixture.usage.outcomes.set([
      .agy: .loaded(
        pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 10, resetsIn: 600)], overage: nil)
    ])
    fixture.usage.gates.set(gates)
    return zip([fixture.wsA.id, fixture.wsB.id], gates).map { workspaceId, gate in
      let task = Task { @MainActor in
        await runtime.usageStore.verifyAgyQuotaExhaustion(
          forModel: "gemini-pro", workspaceId: workspaceId, usage: agyUsage)
      }
      pumpMain(until: { gate.hasEntered })
      return task
    }
  }

  func testGlobalAdapterCommandChangeIsolatesWorkspaceOverriddenEffortsAndAgyVerifications() throws
  {
    let fixture = try makeGlobalIsolationFixture()
    defer {
      Support.shutdownAll(fixture.wc.harnessHubRegistry)
      fixture.wc.session.finalizeHarnessForTermination()
    }
    let runtime = fixture.runtime
    let effortGates = [AsyncGate(), AsyncGate(), AsyncGate()]
    let verifyGates = [AsyncGate(), AsyncGate()]
    defer { for gate in effortGates + verifyGates { gate.release() } }

    runtime.modelProbeStore.canLaunchCLI = { _ in true }
    fixture.models.cliEfforts.set(["reported-m": "high"])
    fixture.models.cliEffortGates.set(effortGates)
    let fallback = HarnessEffortCandidates(
      options: [.init(value: "low", detail: nil), .init(value: "high", detail: nil)],
      recommended: nil)
    func startEffort(_ ws: UUID?, _ folder: String, _ gate: AsyncGate) -> Task<String?, Never> {
      let task = Task { @MainActor in
        await runtime.modelProbeStore.fetchCLIEffort(
          for: .claude, model: "reported-m", folder: folder,
          customAdapterCommand: .some(fixture.claudeCmd), workspaceId: ws, fallback: fallback)
      }
      pumpMain(until: { gate.hasEntered })
      return task
    }
    let efforts = [
      startEffort(fixture.wsA.id, repo.root, effortGates[0]),
      startEffort(fixture.wsB.id, fixture.dirB.path, effortGates[1]),
      startEffort(nil, repo.root, effortGates[2]),
    ]
    let verifies = try startAgyVerifications(in: fixture, gates: verifyGates)

    let nextClaude = fakeACPCommand(cliStyle: "claude") + " --add-model next"
    fixture.wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, nextClaude), scope: .global)
    fixture.wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, fixture.agyCmd + " --debug"),
      scope: .global)

    XCTAssertEqual(effortGates.map(\.wasCancelled), [true, false, true])
    XCTAssertEqual(verifyGates.map(\.wasCancelled), [true, false])
    effortGates[1].release()
    verifyGates[1].release()
    XCTAssertEqual(
      try Support.awaitMain {
        [await efforts[0].value, await efforts[1].value, await efforts[2].value]
      }, [nil, "high", nil])
    XCTAssertEqual(
      try Support.awaitMain { [await verifies[0].value, await verifies[1].value] },
      [.inconclusive, .notExhausted])
  }

  func testLiveModelPaletteEffortsFollowConnectedParentCommandAfterSettingsChange() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let cmdA =
      fakeACPCommand(cliStyle: "claude")
      + " --efforts-json '{\"fake-small\":{\"values\":[\"low\",\"high\"]}}'"
    let cmdB = fakeACPCommand(cliStyle: "claude") + " --add-model other"
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = cmdA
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
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, cmdB),
      scope: .workspace, target: wc.workspaces[0])

    let fetchedChoice = HarnessModelChoice(
      configId: "model", currentValue: "fake-small",
      options: [.init(value: "fake-small", name: "Small")])
    models.outcomes.set([
      .claude: .fetched(
        choice: fetchedChoice, origin: .acp,
        efforts: [
          "fake-small": .init(
            options: [.init(value: "low", detail: nil), .init(value: "high", detail: nil)],
            recommended: "high", isFetched: true)
        ])
    ])
    models.cliEfforts.set(["fake-small": "low"])
    models.calls.set([])
    models.cliEffortCalls.set([])

    let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
    stream.openModelPalette()
    let palette = try XCTUnwrap(wc.model.harnessModelPalette)
    let row = try XCTUnwrap(palette.content.rows.first { $0.id == "claude/option/fake-small" })
    XCTAssertNotNil(palette.defaultEffort(of: row))
    palette.tapEfforts(of: row.id)
    pumpMain(until: { !models.calls.get().isEmpty && !models.cliEffortCalls.get().isEmpty })
    XCTAssertEqual(models.calls.get().map(\.command), [cmdA])
    XCTAssertEqual(models.cliEffortCalls.get().map(\.command), [cmdA])
  }

  func testManagedInstallationUpdatePreventsCrossGenerationEffortProbingOnOldSession() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let tab = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root)?.tab)
    let stream = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel)
    let managedAdapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: [
        "--cli-style", "claude", "--efforts-json",
        "{\"fake-small\":{\"values\":[\"low\",\"high\"]}}",
      ])
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: tab.harnessBody?.conversationId.uuidString,
          cwd: self.repo.root, workspaceId: wc.current.id, kind: .claude,
          launcher: { _ in managedAdapter }))
    }
    tab.harnessBody?.attachHub(hub)
    let baseEfforts = try XCTUnwrap(stream.efforts)
    let modelTarget = HarnessModelPaletteTarget.live(
      stream: stream, hub: hub, runtime: wc.harnessRuntime,
      settings: { wc.session.harnessTabSettings(for: tab) }, openAdapterSettings: { _ in })
    let effortTarget = HarnessEffortPaletteTarget.live(
      stream: stream, hub: hub, efforts: baseEfforts)
    XCTAssertEqual(modelTarget.efforts?.probeSource(.claude)?.installationGeneration, 0)
    XCTAssertEqual(effortTarget.efforts.probeSource(.claude)?.installationGeneration, 0)

    wc.harnessRuntime.invalidateAdapterConfiguration(for: .claude, scope: .installation)
    XCTAssertNil(modelTarget.efforts?.probeSource(.claude))
    XCTAssertNil(effortTarget.efforts.probeSource(.claude))

    models.calls.set([])
    models.cliEffortCalls.set([])
    models.cliEfforts.set(["fake-small": "high"])
    let palette = try XCTUnwrap(
      HarnessEffortPaletteModel(
        workspaceId: wc.current.id, tabId: tab.id, target: effortTarget,
        localization: wc.localization))
    XCTAssertEqual(palette.state.options?.map(\.value), ["low", "high"])
    XCTAssertTrue(models.calls.get().isEmpty)
    XCTAssertTrue(models.cliEffortCalls.get().isEmpty)
  }
}
