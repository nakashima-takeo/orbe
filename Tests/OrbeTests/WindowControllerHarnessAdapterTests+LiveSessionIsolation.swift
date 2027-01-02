import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testWorkspaceAdapterCommandChangeIsolatesOtherWorkspaceRecoveryWaitAndVerifiedChoice()
    throws
  {
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-iso-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    let claudeCmd =
      fakeACPCommand(cliStyle: "claude")
      + " --add-model default --default-model-description Sonnet"
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = claudeCmd
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "a", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(name: "b", rootPath: dirB.path, activeTab: 0, tabs: []),
      ], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let hubB = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          cwd: dirB.path, workspaceId: wc.workspaces[1].id, kind: .claude,
          launcher: wc.session.makeHarnessAdapterLauncher(for: wc.workspaces[1])))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude, "default")])
    world.install(on: hubB)
    world.exhaust(.claude)
    hubB.submitHuman("!say B待機")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(hubB) })
    let sourceB = wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.workspaces[1].id)
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [.init(value: "default", name: "Default", description: "Opus 4.6")])
    hubB.recordModelChoice(opus, from: sourceB, isRecoveryVerification: true)
    let waitGenBefore = hubB.rootSession.recoveryWait?.generation

    wc.session.applySetting(
      SettingChange(
        SettingKeys.harnessAdapterCommandClaude,
        fakeACPCommand(cliStyle: "claude") + " --add-model x"),
      scope: .workspace, target: wc.workspaces[0])
    XCTAssertEqual(hubB.verifiedModelChoice(for: .claude, validFor: sourceB), opus)
    XCTAssertEqual(hubB.rootSession.recoveryWait?.generation, waitGenBefore)
    XCTAssertEqual(hubB.adapterConfigurationGenerations[.claude] ?? 0, 0)

    let hubA = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          cwd: self.repo.root, workspaceId: wc.workspaces[0].id, kind: .claude,
          launcher: wc.session.makeHarnessAdapterLauncher(for: wc.workspaces[0])))
    }
    let sourceA = wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.workspaces[0].id)
    hubA.showRootExhaustedStopBanner(
      .init(candidates: [.init(kind: .claude, model: "default", reason: .poolReserved)]))
    hubA.recordModelChoice(opus, from: sourceA, isRecoveryVerification: true)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, claudeCmd),
      scope: .workspace, target: wc.workspaces[0])
    XCTAssertNil(hubA.verifiedModelChoice(for: .claude))
    XCTAssertEqual(hubB.verifiedModelChoice(for: .claude, validFor: sourceB), opus)
    XCTAssertEqual(hubB.adapterConfigurationGenerations[.claude] ?? 0, 0)
  }

  func testConnectedClaudeEffortPopoverProbesConnectedCommandAfterSettingsChange() throws {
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
    models.cliEfforts.set(["fake-small": "high"])
    models.calls.set([])
    models.cliEffortCalls.set([])

    wc.showHarnessEffortPalette(for: tab)
    let palette = try XCTUnwrap(wc.model.harnessEffortPalette)
    pumpMain(until: { !models.calls.get().isEmpty && !models.cliEffortCalls.get().isEmpty })
    XCTAssertEqual(models.calls.get().map(\.command), [cmdA])
    XCTAssertEqual(models.cliEffortCalls.get().map(\.command), [cmdA])
    pumpMain(until: { palette.content.rows.first { $0.value == "high" }?.note != nil })
    XCTAssertEqual(palette.state.recommended, "high")
  }

  func testHomeTabInitialDraftUsesHomeDirectoryCwdInsteadOfWorkspaceRoot() throws {
    let usage = StubHarnessUsageProvider()
    usage.outcomes.set([.agy: .notQueried])
    HarnessUsageProviderFactory.makeOverride = { usage }
    let homeDir = HomeFolder.url.path
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = "./bin/agy acp"
    global[SettingKeys.harnessAdapterCommandCodex] = fakeACPCommand(cliStyle: "codex")
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try wc.harnessConfigStore.setGlobalFallbackPriority([
      Support.fake(.agy, "gemini-pro"), Support.fake(.codex, "fake-small"),
    ])
    let base = try wc.harnessRuntime.adapterResolver.resolveCommand(
      for: .agy, settings: wc.settingsStore.effective(override: nil))
    wc.harnessRuntime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: base.inDirectory(repo.root)))

    let homeTab = wc.session.makeHomeTab(
      in: wc.workspaces[0],
      group: wc.session.group(for: homeDir, in: wc.workspaces[0]))
    wc.session.connectConversation(of: homeTab, in: wc.workspaces[0])
    XCTAssertEqual(homeTab.harnessBody?.draftConfig?.kind, .agy)
    XCTAssertEqual(homeTab.harnessBody?.draftConfig?.model, "gemini-pro")
  }

  func testDisplayQuotaModelHintsEmitsNotificationWhenDisconnectedClaudeParentPrunesVerifiedChoice()
    throws
  {
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      fakeACPCommand(cliStyle: "claude")
      + " --add-model default --default-model-description Sonnet"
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
    let otherOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!say 別タブ"))
    let otherTab = try XCTUnwrap(wc.session.controlResolveTab(otherOpened.tabId))
    pumpMain(until: {
      guard case .live(let otherHub) = otherTab.harnessBody?.binding else { return false }
      return Support.outcomeCount(in: otherHub) >= 1
    })
    Support.awaitMainVoid { await hub.rootSession.releaseConnection(exited: false) }
    XCTAssertEqual(hub.rootSession.process, .none)
    XCTAssertEqual(
      wc.harnessQuotaModelHints(for: tab), .init(claudeDefaultDescription: "Sonnet"))

    try wc.harnessConfigStore.setPoolReserved(true, kind: .claude, poolId: "plan")
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [.init(value: "default", name: "Default", description: "Opus 4.6")])
    hub.showRootExhaustedStopBanner(
      .init(candidates: [.init(kind: .claude, model: "default", reason: .poolReserved)]))
    let source = wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.current.id)
    let beforeRecord = wc.harnessRuntime.policySignals.revision
    hub.recordModelChoice(opus, from: source, isRecoveryVerification: true)
    XCTAssertGreaterThan(wc.harnessRuntime.policySignals.revision, beforeRecord)
    XCTAssertEqual(
      wc.harnessQuotaModelHints(for: tab), .init(claudeDefaultDescription: "Opus 4.6"))

    let beforePrune = wc.harnessRuntime.policySignals.revision
    hub.dismissRootExhaustedStopBanner()
    XCTAssertGreaterThan(wc.harnessRuntime.policySignals.revision, beforePrune)
    XCTAssertEqual(
      wc.harnessQuotaModelHints(for: tab), .init(claudeDefaultDescription: "Sonnet"))
  }
}
