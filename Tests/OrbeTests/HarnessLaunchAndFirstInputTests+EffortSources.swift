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
    for kind in HarnessAgentKind.allCases {
      try checkDefaultEffortEditorProtectionAndInvalidation(for: kind)
    }
  }

  private func checkDefaultEffortEditorProtectionAndInvalidation(
    for kind: HarnessAgentKind
  ) throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let commands = HarnessAgyConversationCommands()
    let model = "gemini-y"
    let workspace = UUID()
    let a = runtime.probeSource(
      for: kind, workspaceId: workspace, customAdapterCommand: commands.first)
    let b = runtime.probeSource(
      for: kind, workspaceId: workspace, customAdapterCommand: commands.second)
    provider.outcomes.set([
      kind: .fetched(
        choice: .init(
          configId: "model", currentValue: "", options: [.init(value: model, name: model)]),
        origin: kind == .agy ? .cliModels : .acp,
        efforts: [model: .init(options: [.init(value: "high", detail: nil)], recommended: nil)])
    ])
    let source = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore, folder: { "" },
      probeSource: {
        runtime.probeSource(for: $0, workspaceId: workspace, customAdapterCommand: commands.first)
      })
    installInterleavedEffortFetch(
      on: runtime, kind: kind, model: model, otherSource: b, effort: "low")
    let earlier = ContinuousClock.now
    if kind == .agy { runtime.effortCatalog.record(.opened(source: a, effort: "high")) }
    let localization = LocalizationStore(language: .ja)
    let editor = HarnessDefaultEffortEditor(
      kind: kind, model: model, source: source, localization: localization)
    pumpMain(
      until: {
        editor.content.rows.compactMap(\.value) == ["high"]
          && (kind != .agy || editor.content.rows.first?.note != nil)
      }, "編集画面の取得完了")
    runtime.effortCatalog.record(
      .reported(kind: kind, model: model, effort: nil, connectedAt: earlier, source: a))
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["high"])
    if kind == .agy {
      XCTAssertEqual(
        editor.content.rows.first?.note, localization.format(.harnessEffortCLISetting, "high"))
    }
    let observedChange = LockedBox(false)
    withObservationTracking {
      _ = editor.content
    } onChange: {
      observedChange.set(true)
    }
    runtime.invalidateAdapterConfiguration(for: kind, scope: .all)
    XCTAssertTrue(observedChange.get())
    XCTAssertTrue(editor.content.rows.compactMap(\.value).isEmpty)
  }

  private func installInterleavedEffortFetch(
    on runtime: HarnessRuntime, kind: HarnessAgentKind, model: String,
    otherSource: HarnessProbeSource, effort: String
  ) {
    let commit = runtime.modelProbeStore.commitModelCache
    runtime.modelProbeStore.commitModelCache = { choice, origin, probeSource, expired in
      let result = commit(choice, origin, probeSource, expired)
      runtime.effortCatalog.recordFetched(
        [model: .init(options: [.init(value: effort, detail: nil)], recommended: nil)],
        for: kind, startedAt: .now, source: otherSource)
      return result
    }
  }
}

extension HarnessLaunchAndFirstInputTests {
  func testDraftEffortKeepsTheSelectedResponseAcrossAnotherTargetFetch() throws {
    for kind in [HarnessAgentKind.agy, .claude, .codex] {
      try checkDraftEffort(for: kind)
    }
  }

  func testDraftEffortSyncKeepsFetchedCandidatesAndLoaderWhenDraftSourceSettles() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let commands = HarnessAgyConversationCommands()
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = commands.first
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer { wc.session.finalizeHarnessForTermination() }
    let runtime = wc.harnessRuntime
    let model = "gemini-y"
    let workspace = wc.current.id
    let settled = runtime.probeSource(
      for: .agy, workspaceId: workspace, customAdapterCommand: commands.first)
    var unsettled = settled
    unsettled.agyModels = nil
    var resolved = false
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    provider.outcomes.set([
      .agy: .fetched(
        choice: .init(
          configId: "model", currentValue: "", options: [.init(value: model, name: model)]),
        origin: .cliModels,
        efforts: [
          model: .init(
            options: [.init(value: "low", detail: nil), .init(value: "high", detail: nil)],
            recommended: nil)
        ])
    ])
    let source = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
      folder: { self.repo.root }, probeSource: { _ in resolved ? settled : unsettled })
    installInterleavedEffortFetch(
      on: runtime, kind: .agy, model: model,
      otherSource: runtime.probeSource(
        for: .agy, workspaceId: UUID(), customAdapterCommand: commands.second),
      effort: "medium")
    runtime.effortCatalog.record(.opened(source: settled, effort: "high"))
    let target = HarnessEffortPaletteTarget(
      readState: {
        HarnessEffortTargetState(
          kind: .agy, model: model, current: "low", options: nil, recommended: nil,
          draftSource: source.target(for: .agy), blocker: nil)
      },
      applyEffort: .sync { _ in .changed }, efforts: source)
    let palette = try XCTUnwrap(
      HarnessEffortPaletteModel(workspaceId: workspace, tabId: 1, target: target))
    pumpMain(until: { gate.hasEntered })
    resolved = true
    gate.release()
    pumpMain(
      until: {
        palette.content.rows.compactMap(\.value) == ["low", "high"]
          && palette.content.rows.first(where: { $0.value == "high" })?.note != nil
      }, "解決後の draftSource で取得結果と CLI 設定値を維持する")
    XCTAssertEqual(provider.calls.get().count, 1)
    XCTAssertEqual(palette.selection.id, "low")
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
    store.commitModelCache = { choice, origin, source, expired in
      let result = commit(choice, origin, source, expired)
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
