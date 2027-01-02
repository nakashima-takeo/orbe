import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension SettingsPaletteHarnessFallbackTests {
  func testFallbackPickerShowsOnlyTheSelectedAgyCommandsProbeStatus() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let commands = HarnessAgyConversationCommands()
    let store = runtime.modelProbeStore
    let context = makeContext(store: runtime.configStore, modelProbeStore: store)
    func picker(_ command: String) throws -> SettingsPaletteModel {
      let palette = makePalette(context: context)
      palette.values.apply(
        SettingChange(SettingKeys.harnessAdapterCommandAgy, command), scope: .global)
      palette.openSubpalette(.harnessFallback)
      palette.render.selected = try XCTUnwrap(
        palette.render.rows.firstIndex { $0.label == "候補を追加" })
      palette.render.onActivate()
      palette.render.query = "agy"
      palette.render.onQueryChange()
      return palette
    }
    let gate = AsyncGate()
    defer { gate.release() }
    models.gates.set([gate])
    models.outcomes.set([.agy: .failed("取得失敗")])
    let task = Task { @MainActor in
      await store.fetchModels(for: .agy, customAdapterCommand: commands.first, condition: .always)
    }
    pumpMain(until: { gate.hasEntered })
    for command in [commands.first, commands.second] {
      let palette = try picker(command)
      let label = L10n.string(
        command == commands.first
          ? .harnessModelPopoverFetchingModels : .harnessModelPopoverFetchModels, .ja)
      XCTAssertEqual(
        try XCTUnwrap(palette.render.rows.first { $0.label == label }).enabled,
        command == commands.second)
    }
    gate.release()
    HarnessEngineTestSupport.awaitMainVoid { _ = await task.value }
    for command in [commands.first, commands.second] {
      XCTAssertEqual(
        try picker(command).render.rows.contains { $0.label == "取得失敗" }, command == commands.first)
    }
  }

  func testAgyPriorityUsesTheQuotaOfTheOpenedWorkspace() throws {
    let commands = HarnessAgyConversationCommands()
    let configStore = HarnessConfigStore.open()
    defer { configStore.close() }
    try configStore.setGlobalFallbackPriority([
      HarnessFallbackCandidate(kind: .agy, model: "gemini-x")
    ])
    let limit = L10n.string(.settingsHarnessFallbackStatusLimit, .ja)
    for isExhausted in [true, false] {
      let usageStore = HarnessFallbackFixtures.agyUsageStore(
        [(commands.second, isExhausted ? 100 : 10), (commands.first, isExhausted ? 10 : 100)],
        frontCommand: commands.first)
      XCTAssertEqual(
        usageStore.quota(for: .agy).pools.first?.fiveHour?.usedPercent, isExhausted ? 10 : 100)
      let context = HarnessSettingsContext(
        configStore: configStore, workspaceId: workspaceId, workspaceName: "orbe-ws",
        repositoryTarget: nil, userRoot: TestScratch.caseDir,
        scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in }, usageStore: usageStore)
      let palette = makePalette(context: context)
      for (command, scope) in [
        (commands.first, SettingsScope.global), (commands.second, .workspace),
      ] {
        palette.values.apply(
          SettingChange(SettingKeys.harnessAdapterCommandAgy, command), scope: scope)
      }
      palette.openSubpalette(.harnessFallback)

      let candidate = try XCTUnwrap(palette.render.rows.first { $0.label == "gemini-x (agy)" })
      let texts = try renderRowTexts(candidate)
      XCTAssertEqual(texts.contains(limit), isExhausted)
      XCTAssertEqual(texts.contains("5h 10%"), !isExhausted)
    }
  }

  func testFallbackListObservesTargetSpecificEffortUpdatesAndInvalidation() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let commands = HarnessAgyConversationCommands()
    let model = "gemini-x"
    try runtime.configStore.setGlobalFallbackPriority([
      HarnessFallbackCandidate(kind: .agy, model: model)
    ])
    try runtime.configStore.setDefaultEffort("high", kind: .agy, model: model)
    let first = runtime.probeSource(
      for: .agy, workspaceId: workspaceId, customAdapterCommand: commands.first)
    let second = runtime.probeSource(
      for: .agy, workspaceId: workspaceId, customAdapterCommand: commands.second)
    let effort = HarnessReportedEffort([
      HarnessACPConfigOption(
        id: "effort", name: "effort", category: "thought_level", currentValue: "high",
        options: ["low", "high"].map { HarnessACPSelectOption(value: $0, name: $0) })
    ])
    runtime.effortCatalog.record(
      .reported(kind: .agy, model: model, effort: effort, connectedAt: .now, source: first))
    runtime.effortCatalog.recordFetched(
      [model: .init(options: [], recommended: nil)], for: .agy, startedAt: .now, source: second)

    let context = makeContext(store: runtime.configStore, modelProbeStore: runtime.modelProbeStore)
    let palette = makePalette(context: context)
    palette.values.apply(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, commands.second), scope: .global)
    palette.openSubpalette(.harnessFallback)
    func rowLabels() throws -> [String] {
      let row = try XCTUnwrap(palette.render.rows.first { $0.label == "\(model) (agy)" })
      return try renderRowLabels(row)
    }

    XCTAssertTrue(try rowLabels().contains("\(model) (agy)"))
    XCTAssertFalse(try rowLabels().contains("\(model) (agy) · high"))
    runtime.effortCatalog.markUnfetched(for: .agy, scope: .all)
    nextTurn()
    XCTAssertTrue(try rowLabels().contains("\(model) (agy) · high"))
    runtime.effortCatalog.recordFetched(
      [model: .init(options: [], recommended: nil)], for: .agy, startedAt: .now, source: second)
    nextTurn()
    XCTAssertFalse(try rowLabels().contains("\(model) (agy) · high"))
    runtime.effortCatalog.record(
      .reported(kind: .agy, model: model, effort: effort, connectedAt: .now, source: second))
    nextTurn()
    XCTAssertTrue(try rowLabels().contains("\(model) (agy) · high"))
    runtime.effortCatalog.recordFetched(
      [model: .init(options: [], recommended: nil)], for: .agy, startedAt: .now, source: second)
    nextTurn()
    XCTAssertTrue(try rowLabels().contains("\(model) (agy) · high"))
  }

  private func renderRowLabels(_ item: PaletteModel.RowItem) throws -> [String] {
    enableSwiftUIAccessibility()
    let view = try XCTUnwrap(item.customContent)
      .frame(width: 440, height: 32)
      .environment(\.localization, LocalizationStore(language: .ja))
    let window = OrbeWindowFake()
    window.setFrame(NSRect(x: 0, y: 0, width: 460, height: 48), display: false)
    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(x: 0, y: 0, width: 460, height: 48)
    window.contentView = hosting
    defer { window.contentView = nil }
    flush(window)
    return try accessibilityNodes(in: window).compactMap(\.label)
  }
}
