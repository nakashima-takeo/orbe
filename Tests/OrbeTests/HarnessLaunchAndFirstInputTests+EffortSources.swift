import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testDefaultEffortNoteFollowsTheOpeningCommandWithIdenticalChoices() throws {
    HarnessModelProbeProviderFactory.makeOverride = { StubHarnessModelProbeProvider() }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let base =
      "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy "
      + "--efforts-json '\(HarnessEffortTestCase.onlySmall)' --cli-effort "
    let localization = LocalizationStore(language: .ja)
    for value in ["high", "low"] {
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = base + value
      let settings = EffectiveSettings(layer)
      _ = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .agy, model: "fake-small",
            launcher: runtime.makeAdapterLauncher { settings }))
      }
    }
    for value in ["high", "low"] {
      let source = HarnessDefaultEffortSource(
        configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
        folder: { TestScratch.caseDir.path },
        probeSource: {
          runtime.probeSource(for: $0, workspaceId: workspace, customAdapterCommand: base + value)
        })
      let editor = HarnessDefaultEffortEditor(
        kind: .agy, model: "fake-small",
        source: source, localization: localization)
      pumpMain(until: { editor.content.rows.first?.note != nil }, "起動時の CLI 設定の反映")
      XCTAssertEqual(
        editor.content.rows.first?.note, localization.format(.harnessEffortCLISetting, value))
      XCTAssertEqual(editor.content.rows.compactMap(\.value), ["low", "medium", "high"])
    }
  }

  func testDefaultEffortUsesResponseWhenAnotherFetchFinishesBeforeTheEditorResumes() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    let commands = HarnessAgyConversationCommands()
    let model = "gemini-y"
    let workspace = UUID()
    let a = runtime.probeSource(
      for: .agy, workspaceId: workspace, customAdapterCommand: commands.first)
    let b = runtime.probeSource(
      for: .agy, workspaceId: workspace, customAdapterCommand: commands.second)
    let choices = HarnessEffortCandidates(
      options: [.init(value: "high", detail: nil)], recommended: nil)
    let choice = HarnessModelChoice(
      configId: "model", currentValue: "", options: [.init(value: model, name: model)])
    provider.outcomes.set([
      .agy: .fetched(choice: choice, origin: .cliModels, efforts: [model: choices])
    ])
    let source = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: store,
      folder: { "" }, probeSource: { _ in a })
    let commit = store.commitModelCache
    let catalog = runtime.effortCatalog
    store.commitModelCache = { choice, origin, source in
      let result = commit(choice, origin, source)
      catalog.recordFetched(
        [model: .init(options: [.init(value: "low", detail: nil)], recommended: nil)],
        for: .agy, startedAt: .now, source: b)
      return result
    }
    catalog.record(.opened(source: a, effort: "high"))
    let localization = LocalizationStore(language: .ja)
    let editor = HarnessDefaultEffortEditor(
      kind: .agy, model: model, source: source, localization: localization)
    pumpMain(until: { editor.content.rows.first?.note != nil }, "編集画面の取得完了")
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["high"])
    XCTAssertEqual(
      editor.content.rows.first?.note, localization.format(.harnessEffortCLISetting, "high"))
  }
}
