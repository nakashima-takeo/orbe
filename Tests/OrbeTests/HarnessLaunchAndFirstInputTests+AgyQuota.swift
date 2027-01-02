import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testModelPaletteUsesTheAgyQuotaOfTheOpenedWorkspace() throws {
    let commands = HarnessAgyConversationCommands()
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-palette-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = commands.first
    var workspace = SettingsLayer()
    workspace[SettingKeys.harnessAdapterCommandAgy] = commands.second
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "front", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(
          name: "other", rootPath: otherDir.path, activeTab: 0, tabs: [],
          settingsOverride: workspace),
      ], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let model = "gemini-x"
    let otherWs = wc.workspaces[1]
    wc.harnessHubRegistry.recordSessionModelChoice(
      .init(configId: "model", currentValue: model, options: [.init(value: model, name: model)]),
      from: wc.harnessRuntime.probeSource(for: .agy, workspaceId: otherWs.id).inDirectory(
        otherDir.path))
    let otherTab = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 1, cwd: otherDir.path)?.tab)
    let stream = try XCTUnwrap(wc.harnessHost(of: otherTab)?.streamModel)
    let store = wc.harnessRuntime.usageStore
    pumpMain(until: { store.canRefreshManually }, "使用量を手動更新できる状態")

    for isExhausted in [true, false] {
      for (command, percent) in [
        (commands.second, isExhausted ? 100 : 10), (commands.first, isExhausted ? 10 : 100),
      ] {
        HarnessFallbackFixtures.load(agyUsage: percent, of: command, from: provider, into: store)
      }
      XCTAssertEqual(
        store.quota(for: .agy).pools.first?.fiveHour?.usedPercent, isExhausted ? 10 : 100)
      XCTAssertEqual(
        store.launchQuotas(agyCommand: commands.second)[.agy]?.pools.first?.fiveHour?.usedPercent,
        isExhausted ? 100 : 10)

      let target = try XCTUnwrap(
        HarnessModelPaletteTarget.draft(
          stream: stream, runtime: wc.harnessRuntime, workspaceId: otherWs.id,
          settings: { wc.session.harnessTabSettings(for: otherTab) },
          openAdapterSettings: { _ in }))
      XCTAssertEqual(
        target.launchQuotas[.agy]?.pools.first?.fiveHour?.usedPercent, isExhausted ? 100 : 10)
      let palette = try XCTUnwrap(
        HarnessModelPaletteModel(
          workspaceId: otherWs.id, tabId: otherTab.id, target: target,
          localization: wc.localization))
      XCTAssertEqual(
        palette.content.rows.first { $0.id == "agy/option/\(model)" }?.isUnavailable, isExhausted)
      XCTAssertEqual(
        palette.content.sections.first { $0.kind == .agy }?.headerPool?.fiveHour?.usedPercent,
        isExhausted ? 100 : 10)
    }
  }
}

extension HarnessLaunchAndFirstInputTests {
  func testLivePaletteUsesOnlyTheConnectedAgyQuotaForModelChanges() throws {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let commands = HarnessAgyConversationCommands()
    let first = commands.first + " --add-model gemini-pro --add-model gemini-flash"
    let second = commands.second + " --add-model gemini-pro --add-model gemini-flash"
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = first
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    body.updateFreshDraft { $0.select(kind: .agy, model: "gemini-pro") }
    stream.composer.updateDraftFromUser("!say 開始")
    stream.submitComposer()
    let store = wc.harnessRuntime.usageStore
    pumpMain(until: {
      guard let hub = stream.liveHub else { return false }
      return Support.outcomeCount(in: hub) == 1 && store.canRefreshManually
    })
    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, second))
    pumpMain(until: { store.canRefreshManually })
    for percent in [nil, 100, 25] {
      if let percent {
        HarnessFallbackFixtures.load(
          agyUsage: percent, of: first, from: provider, into: store)
      }
      HarnessFallbackFixtures.load(agyUsage: 10, of: second, from: provider, into: store)
      stream.openModelPalette()
      let section = try XCTUnwrap(
        wc.model.harnessModelPalette?.content.sections.first { $0.kind == .agy })
      XCTAssertEqual(section.headerPool?.fiveHour?.usedPercent, percent)
      XCTAssertEqual(
        section.rows.first { $0.id == "agy/option/gemini-flash" }?.isUnavailable, percent == 100)
      wc.dismissPalette()
    }
  }

  func testDraftModelPaletteShowsProgressAndFailureOnlyForItsCommand() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let commands = HarnessAgyConversationCommands()
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = commands.second
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer { wc.session.finalizeHarnessForTermination() }
    let (_, stream) = try launchDraft(in: wc)
    stream.openModelPalette()
    let palette = try XCTUnwrap(wc.model.harnessModelPalette)
    let store = wc.harnessRuntime.modelProbeStore
    for command in [commands.first, commands.second] {
      let gate = AsyncGate()
      defer { gate.release() }
      models.outcomes.set([.agy: .failed("取得失敗")])
      models.gates.set([gate])
      let task = Task { @MainActor in
        await store.fetchModels(for: .agy, customAdapterCommand: command, condition: .always)
      }
      pumpMain(until: { gate.hasEntered })
      palette.sync()
      XCTAssertEqual(
        palette.content.sections.first { $0.kind == .agy }?.isFetching, command == commands.second)
      gate.release()
      Support.awaitMainVoid { _ = await task.value }
      palette.sync()
      XCTAssertEqual(
        palette.content.rows.contains { $0.id == "agy/fetch-error" }, command == commands.second)
    }
  }

  func testOtherCLIParentModelPaletteUsesConfiguredAgyQuotaEvenWhileInspectingAgyChild() throws {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let commands = HarnessAgyConversationCommands()
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    global[SettingKeys.harnessAdapterCommandAgy] = commands.first
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try wc.harnessConfigStore.setGlobalFallbackPriority([Support.fake(.agy, "fake-small")])
    let (body, stream) = try launchDraft(in: wc)
    body.updateFreshDraft { $0.select(kind: .codex, model: "fake-small") }
    let gate = TestScratch.caseDir.appendingPathComponent("agy-child-palette")
    defer { try? Data().write(to: gate) }
    stream.composer.updateDraftFromUser(
      try Support.toolLine(
        "Agent",
        ["cli": "agy", "model": "fake-small", "prompt": "!await-file \(gate.path)\n!say 子"]))
    stream.submitComposer()
    let store = wc.harnessRuntime.usageStore
    pumpMain(until: {
      guard let hub = stream.liveHub else { return false }
      return Support.deliveredItems(in: hub, sessionId: "s2").count == 1
        && store.canRefreshManually
    })
    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, commands.second))
    pumpMain(until: { store.canRefreshManually })
    wc.harnessHubRegistry.recordSessionModelChoice(
      .init(
        configId: "model", currentValue: "gemini-flash",
        options: [.init(value: "gemini-flash", name: "gemini-flash")]),
      from: wc.harnessRuntime.probeSource(for: .agy, workspaceId: wc.current.id))

    for (firstPercent, secondPercent, unavailable) in [(100, 15, false), (15, 100, true)] {
      HarnessFallbackFixtures.load(
        agyUsage: firstPercent, of: commands.first, from: provider, into: store)
      HarnessFallbackFixtures.load(
        agyUsage: secondPercent, of: commands.second, from: provider, into: store)

      for sessionId in ["s1", "s2"] {
        stream.inspectSession(sessionId)
        stream.openModelPalette()
        let section = try XCTUnwrap(
          wc.model.harnessModelPalette?.content.sections.first { $0.kind == .agy })
        XCTAssertEqual(section.headerPool?.fiveHour?.usedPercent, secondPercent)
        XCTAssertEqual(
          section.rows.first { $0.id == "agy/option/gemini-flash" }?.isUnavailable, unavailable)
        wc.dismissPalette()
      }
      XCTAssertEqual(
        stream.usageTarget.quotas[.agy]?.pools.first?.fiveHour?.usedPercent, firstPercent)
    }
  }

  func testDraftModelSelectionRefreshesAgyViaUsageSelectionWithWorkspaceScope() throws {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let commands = HarnessAgyConversationCommands()
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-draft-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    global[SettingKeys.harnessAdapterCommandAgy] = commands.first
    var wsOverride = SettingsLayer()
    wsOverride[SettingKeys.harnessAdapterCommandAgy] = commands.second
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "front", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(
          name: "background", rootPath: otherDir.path, activeTab: 0, tabs: [],
          settingsOverride: wsOverride),
      ], global: global)
    defer { wc.session.finalizeHarnessForTermination() }
    var uptime: TimeInterval = 1_000
    let store = wc.harnessRuntime.usageStore
    store.monotonicNow = { uptime }
    let bgTab = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 1, cwd: otherDir.path)?.tab)
    let bgStream = try XCTUnwrap(wc.harnessHost(of: bgTab)?.streamModel)
    let target = try XCTUnwrap(
      HarnessModelPaletteTarget.draft(
        stream: bgStream, runtime: wc.harnessRuntime, workspaceId: wc.workspaces[1].id,
        settings: { wc.session.harnessTabSettings(for: bgTab) },
        openAdapterSettings: { _ in }))
    let palette = try XCTUnwrap(
      HarnessModelPaletteModel(
        workspaceId: wc.workspaces[1].id, tabId: bgTab.id, target: target,
        localization: wc.localization))
    pumpMain(until: { store.canRefreshManually })

    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    provider.calls.set([])
    uptime += 1_000
    palette.tap("agy/default")
    pumpMain(until: { gate.hasEntered })
    XCTAssertEqual(provider.calls.get().map(\.command), [commands.second])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, commands.first),
      scope: .workspace, target: wc.workspaces[1])
    pumpMain(until: { gate.wasCancelled })
    XCTAssertTrue(gate.wasCancelled)
  }

  func testTabSelectionRefreshesConnectedAgyUsageInsteadOfFrontSetting() throws {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let commands = HarnessAgyConversationCommands()
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = commands.first
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    var uptime: TimeInterval = 1_000
    let store = wc.harnessRuntime.usageStore
    store.monotonicNow = { uptime }
    let (body, stream) = try launchDraft(in: wc)
    let firstTab = try XCTUnwrap(wc.activeTab)
    body.updateFreshDraft { $0.select(kind: .agy, model: "fake-small") }
    stream.composer.updateDraftFromUser("!say 開始")
    stream.submitComposer()
    pumpMain(until: {
      guard let hub = stream.liveHub else { return false }
      return Support.outcomeCount(in: hub) == 1 && store.canRefreshManually
    })
    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, commands.second))
    pumpMain(until: { store.canRefreshManually })

    _ = try launchDraft(in: wc)
    pumpMain(until: { store.canRefreshManually })
    provider.calls.set([])
    uptime += 1_000
    wc.session.select(.tab(firstTab))
    pumpMain(until: {
      provider.calls.get().contains { $0.kind == .agy } && store.canRefreshManually
    })
    XCTAssertEqual(
      provider.calls.get().filter { $0.kind == .agy }.map(\.command), [commands.first])
  }

  func testSelectDraftModelWiresFreshAgyManualRetryAcrossFirstLaunch() throws {
    let usage = StubHarnessUsageProvider()
    usage.outcomes.set([.agy: .failed])
    HarnessUsageProviderFactory.makeOverride = { usage }
    let agyLog = HarnessPromptLog(name: "draft-wire-agy")
    let codexLog = HarnessPromptLog(name: "draft-wire-codex")
    let agyCmd =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro "
      + agyLog.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = agyCmd
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex "
      + codexLog.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try wc.harnessConfigStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    let adapter = try wc.harnessRuntime.adapterResolver.resolveCommand(
      for: .agy, settings: wc.settingsStore.effective(override: nil)
    ).inDirectory(repo.root)
    wc.harnessRuntime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    let (_, stream) = try launchDraft(in: wc)
    let tab = try XCTUnwrap(wc.activeTab)
    wc.session.selectDraftModel(kind: .agy, model: "gemini-pro", for: tab)
    XCTAssertNotNil(tab.harnessBody?.draftConfig?.retryLimit)

    stream.composer.updateDraftFromUser("!say 下書き初回再試行")
    stream.submitComposer()
    pumpMain(until: {
      guard let hub = stream.liveHub else { return false }
      return Support.outcomeCount(in: hub) >= 1
    })
    XCTAssertEqual(stream.liveHub?.sessionSnapshot(id: "s1")?.kind, .agy)
    XCTAssertEqual(agyLog.texts, ["!say 下書き初回再試行"])
    XCTAssertTrue(codexLog.texts.isEmpty)
    let summary = wc.harnessRuntime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
      forModel: "gemini-pro", hints: .empty)
    XCTAssertEqual(summary?.isExhausted ?? false, false)
  }
}
