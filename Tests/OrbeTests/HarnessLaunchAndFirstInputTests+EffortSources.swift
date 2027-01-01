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
    var hubs: [HarnessHub] = []
    for value in ["high", "low"] {
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = base + value
      let settings = EffectiveSettings(layer)
      let hub = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .agy, model: "fake-small",
            launcher: runtime.makeAdapterLauncher { settings }))
      }
      hubs.append(hub)
    }
    for value in ["high", "low"] {
      let source = HarnessDefaultEffortSource(
        configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
        folder: { TestScratch.caseDir.path },
        probeSource: {
          runtime.probeSource(for: $0, workspaceId: workspace, customAdapterCommand: base + value)
        })
      let connected = try XCTUnwrap(hubs.first)
      let body = HarnessTabBody(
        conversationId: try XCTUnwrap(UUID(uuidString: connected.conversationId)),
        cwd: connected.cwd, binding: .fresh())
      let stream = HarnessStreamModel(body: body)
      body.attachHub(connected)
      defer { body.detachForClose() }
      let live = try XCTUnwrap(
        HarnessEffortPaletteModel(
          workspaceId: workspace, tabId: 1,
          target: .live(stream: stream, hub: connected, efforts: source),
          localization: localization))
      let note = localization.string(.harnessEffortDefault)
      XCTAssertEqual(live.content.rows.filter { $0.note == note }.compactMap(\.value), ["high"])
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
    let earlier = ContinuousClock.now
    catalog.record(.opened(source: a, effort: "high"))
    let localization = LocalizationStore(language: .ja)
    let editor = HarnessDefaultEffortEditor(
      kind: .agy, model: model, source: source, localization: localization)
    pumpMain(until: { editor.content.rows.first?.note != nil }, "編集画面の取得完了")
    catalog.record(
      .reported(kind: .agy, model: model, effort: nil, connectedAt: earlier, source: a))
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["high"])
    XCTAssertEqual(
      editor.content.rows.first?.note, localization.format(.harnessEffortCLISetting, "high"))
  }
}

extension HarnessLaunchAndFirstInputTests {
  func testDraftEffortKeepsTheSelectedResponseAcrossAnotherTargetFetch() throws {
    for kind in [HarnessAgentKind.agy, .claude, .codex] {
      try checkDraftEffort(for: kind)
    }
  }

  private func checkDraftEffort(for kind: HarnessAgentKind) throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let commands = HarnessAgyConversationCommands()
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommand(for: kind)] = commands.first
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer { wc.session.finalizeHarnessForTermination() }
    let runtime = wc.harnessRuntime
    let model = "gemini-y"
    let choices = HarnessEffortCandidates(
      options: [.init(value: "high", detail: nil)], recommended: nil)
    provider.outcomes.set([
      kind: .fetched(
        choice: .init(
          configId: "model", currentValue: "",
          options: [.init(value: model, name: model)]), origin: kind == .agy ? .cliModels : .acp,
        efforts: [model: choices])
    ])
    let other = runtime.probeSource(
      for: kind, workspaceId: UUID(), customAdapterCommand: commands.second)
    let catalog = runtime.effortCatalog
    let store = runtime.modelProbeStore
    let commit = store.commitModelCache
    store.commitModelCache = { choice, origin, source in
      let result = commit(choice, origin, source)
      catalog.recordFetched(
        [model: .init(options: [.init(value: "low", detail: nil)], recommended: nil)],
        for: kind, startedAt: .now, source: other)
      return result
    }
    let (_, stream) = try launchDraft(in: wc)
    stream.actions.onSetDraftModel(model, kind)
    let source = try XCTUnwrap(stream.efforts)
    let palette = try XCTUnwrap(
      HarnessEffortPaletteModel(
        workspaceId: wc.current.id, tabId: 1,
        target: .draft(stream: stream, efforts: source)))
    pumpMain(until: { palette.content.rows.compactMap(\.value) == ["high"] }, "下書きの候補を取得")
    palette.sync()
    XCTAssertEqual(palette.content.rows.compactMap(\.value), ["high"])
  }
}
