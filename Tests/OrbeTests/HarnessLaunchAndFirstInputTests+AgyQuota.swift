import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testModelPaletteUsesTheAgyQuotaOfTheOpenedWorkspace() throws {
    let commands = HarnessAgyConversationCommands()
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = commands.first
    var workspace = SettingsLayer()
    workspace[SettingKeys.harnessAdapterCommandAgy] = commands.second
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: workspace)
      ], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let model = "gemini-x"
    wc.harnessHubRegistry.recordSessionModelChoice(
      .init(configId: "model", currentValue: model, options: [.init(value: model, name: model)]),
      from: wc.harnessRuntime.probeSource(for: .agy, workspaceId: wc.current.id).inDirectory(
        repo.root))
    let (_, stream) = try launchDraft(in: wc)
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

      stream.openModelPalette()
      let content = try XCTUnwrap(wc.model.harnessModelPalette).content
      XCTAssertEqual(
        content.rows.first { $0.id == "agy/option/\(model)" }?.isUnavailable, isExhausted)
      XCTAssertEqual(
        content.sections.first { $0.kind == .agy }?.headerPool?.fiveHour?.usedPercent,
        isExhausted ? 100 : 10)
      wc.dismissPalette()
    }
  }
}

extension HarnessLaunchAndFirstInputTests {
  func testLivePaletteUsesOnlyTheConnectedAgyQuotaForModelChanges() throws {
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
    let (body, stream) = try launchDraft(in: wc)
    body.updateFreshDraft { $0.select(kind: .agy, model: "fake-small") }
    stream.composer.updateDraftFromUser("!say 開始")
    stream.submitComposer()
    let store = wc.harnessRuntime.usageStore
    pumpMain(until: {
      guard let hub = stream.liveHub else { return false }
      return Support.outcomeCount(in: hub) == 1 && store.canRefreshManually
    })
    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, commands.second))
    pumpMain(until: { store.canRefreshManually })
    for percent in [nil, 100, 25] {
      if let percent {
        HarnessFallbackFixtures.load(
          agyUsage: percent, of: commands.first, from: provider, into: store)
      }
      HarnessFallbackFixtures.load(agyUsage: 10, of: commands.second, from: provider, into: store)
      stream.openModelPalette()
      let section = try XCTUnwrap(
        wc.model.harnessModelPalette?.content.sections.first { $0.kind == .agy })
      XCTAssertEqual(section.headerPool?.fiveHour?.usedPercent, percent)
      XCTAssertEqual(
        section.rows.first { $0.id == "agy/option/fake-large" }?.isUnavailable, percent == 100)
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
}
