import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testDraftEffortFollowsTheDefaultUntilSelectedAndIsUsedFromTheFirstTurn() throws {
    let requests = HarnessRequestLog()
    let efforts = HarnessEffortTestCase.bothModels
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      fakeACPCommand() + " --efforts-json '\(efforts)' "
      + requests.launchArguments.map { "'\($0)'" }.joined(separator: " ")
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    let configStore = wc.harnessRuntime.configStore
    XCTAssertNil(stream.displayedEffort, "モデルが決まるまで effort を出さない")

    body.updateFreshDraft { $0.select(kind: .claude, model: "fake-small") }
    XCTAssertEqual(stream.displayedEffort, .unset)
    try configStore.setDefaultEffort("medium", kind: .claude, model: "fake-small")
    XCTAssertEqual(stream.displayedEffort, .value("medium"))

    wc.harnessRuntime.effortCatalog.recordFetched(
      [
        "fake-small": HarnessEffortCandidates(
          options: HarnessEffortScene.claudeEfforts, recommended: "medium")
      ], for: .claude, startedAt: .now)
    try selectDraftEffort("low", in: wc)
    XCTAssertEqual(stream.displayedEffort, .value("low"))
    try configStore.setDefaultEffort("high", kind: .claude, model: "fake-small")
    XCTAssertEqual(stream.displayedEffort, .value("low"), "選んだ値は既定の変更で変わらない")

    stream.openModelPalette()
    try XCTUnwrap(wc.model.harnessModelPalette).tap("claude/current")
    XCTAssertEqual(stream.displayedEffort, .value("high"), "モデルを選び直すと既定へ戻る")

    try selectDraftEffort("low", in: wc)
    XCTAssertFalse(body.isConnecting, "選択だけでは CLI へ接続しない")
    stream.composer.updateDraftFromUser("!say x")
    stream.submitComposer()
    pumpMain(until: { requests.sent.contains("session/prompt") }, "初回の入力が CLI へ届く")
    XCTAssertEqual(
      requests.sent.filter { $0.hasPrefix("effort=") || $0 == "session/prompt" },
      ["effort=low", "session/prompt"])
  }

  func testDraftEffortFetchesChoicesFromItsOwnAgyCommand() throws {
    try checkAgyEffortChoices(editDefault: false)
  }

  func testDefaultEffortFetchesChoicesFromItsOwnAgyCommand() throws {
    try checkAgyEffortChoices(editDefault: true)
  }

  private func checkAgyEffortChoices(editDefault: Bool) throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let commands = HarnessAgyConversationCommands()
    let model = "gemini-y"
    let choice = HarnessModelChoice(
      configId: "model", currentValue: "", options: [.init(value: model, name: model)])
    let first = HarnessEffortCandidates(
      options: [.init(value: "low", detail: nil)], recommended: nil)
    let second = HarnessEffortCandidates(
      options: [.init(value: "high", detail: nil)], recommended: nil)
    let wc = try restoreAgyDraft(commands, model: model, previous: first)
    defer { wc.session.finalizeHarnessForTermination() }
    let runtime = wc.harnessRuntime
    XCTAssertEqual(
      runtime.effortCatalog.candidates(for: .agy, model: model)?.fetchedOptions?.map(\.value),
      ["low"])
    try runtime.configStore.setDefaultEffort("low", kind: .agy, model: model)
    let (body, stream) = try launchDraft(in: wc)
    body.updateFreshDraft { $0.select(kind: .agy, model: model) }
    let other = runtime.probeSource(
      for: .agy, workspaceId: nil, customAdapterCommand: commands.first)
    let trials: [HarnessEffortCandidates?] = [nil, first, .init(options: [], recommended: nil)]
    for (index, known) in trials.enumerated() {
      if let known {
        runtime.invalidateAdapterConfiguration(
          for: .agy,
          scope: .workspace(
            wc.current.id, affectsFront: false, commands: .matching(commands.second)))
        runtime.effortCatalog.recordFetched(
          [model: known], for: .agy, startedAt: .now, source: other)
      }
      models.outcomes.set([
        .agy: .fetched(choice: choice, origin: .cliModels, efforts: [model: second])
      ])
      XCTAssertEqual(stream.displayedEffort, .value("low"))
      let content: () -> HarnessEffortListContent
      if editDefault {
        let editor = HarnessDefaultEffortEditor(
          kind: .agy, model: model, source: try XCTUnwrap(stream.efforts),
          localization: LocalizationStore(language: .ja))
        content = { editor.content }
      } else {
        wc.showHarnessEffortPalette(for: try XCTUnwrap(wc.current.tabs.last))
        let palette = try XCTUnwrap(wc.model.harnessEffortPalette)
        content = { palette.content }
      }
      guard content().rows.compactMap(\.value).isEmpty else {
        return XCTFail("取得前の選択肢 \(content().rows.compactMap(\.value))")
      }
      pumpMain(until: { content().rows.compactMap(\.value) == ["high"] }, "対象の effort の取得")
      XCTAssertEqual(
        models.calls.get().map(\.command), Array(repeating: commands.second, count: index + 1))
      wc.dismissPalette()
    }
  }

  private func restoreAgyDraft(
    _ commands: HarnessAgyConversationCommands, model: String, previous: HarnessEffortCandidates
  ) throws -> WindowController {
    do {
      let earlier = HarnessRuntime.open(for: .absentOrEmpty)
      earlier.effortCatalog.recordFetched(
        [model: previous], for: .agy, startedAt: .now,
        source: earlier.probeSource(
          for: .agy, workspaceId: nil, customAdapterCommand: commands.first)
      )
      earlier.finalizeForTermination()
    }
    var settings = SettingsLayer()
    settings[SettingKeys.harnessAdapterCommandAgy] = commands.second
    return try restoreWorkspaces([
      WorkspaceState(
        name: "b", rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: settings)
    ])
  }

  private func selectDraftEffort(_ effort: String, in wc: WindowController) throws {
    wc.showHarnessEffortPalette(for: try XCTUnwrap(wc.current.tabs.last))
    let palette = try XCTUnwrap(wc.model.harnessEffortPalette)
    let row = try XCTUnwrap(palette.content.rows.first { $0.value == effort })
    palette.tap(row.id)
    XCTAssertNil(wc.model.harnessEffortPalette, "確定で閉じる")
  }
}

extension HarnessLaunchAndFirstInputTests {
  private func agyWindow(_ command: String) throws -> WindowController {
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = command
    return try restoreWorkspaces([
      WorkspaceState(
        name: "agy", rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: layer)
    ])
  }

  func testConversationEffortsAreSelectableInAgyDraftAndDefaultsBeforeAProbe() throws {
    HarnessModelProbeProviderFactory.makeOverride = { StubHarnessModelProbeProvider() }
    let model = "fake-small"
    let base =
      "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --efforts-json '\(HarnessEffortTestCase.onlySmall)'"
    for suffix in ["", #" --log-file "$PWD/agy.log""#] {
      let wc = try agyWindow(base + suffix)
      let runtime = wc.harnessRuntime
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        wc.session.finalizeHarnessForTermination()
      }
      let workspace = wc.current.id
      let settings = runtime.effectiveSettingsForWorkspace(workspace)
      let folder = repo.root
      _ = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            cwd: folder, workspaceId: workspace, kind: .agy, model: model,
            launcher: runtime.makeAdapterLauncher { settings }))
      }
      runtime.invalidateAdapterConfiguration(
        for: .agy, scope: .workspace(UUID(), affectsFront: false))
      let (body, stream) = try launchDraft(in: wc)
      body.updateFreshDraft { $0.select(kind: .agy, model: model) }
      let source = try XCTUnwrap(stream.efforts)
      let editor = HarnessDefaultEffortEditor(
        kind: .agy, model: model, source: source,
        localization: LocalizationStore(language: .ja))
      XCTAssertEqual(editor.content.rows.compactMap(\.value), ["low", "medium", "high"], suffix)
      XCTAssertTrue(editor.save("low"))
      try selectDraftEffort("high", in: wc)
      XCTAssertEqual(stream.displayedEffort, .value("high"))
      let target = try XCTUnwrap(source.target(for: .agy))
      XCTAssertNil(runtime.effortCatalog.fetchedCandidates(for: target)[model])
      let other = runtime.probeSource(
        for: .agy, workspaceId: nil, customAdapterCommand: "other acp")
      XCTAssertNil(runtime.effortCatalog.candidates(for: other, model: model))
    }
  }

  func testDefaultEffortKeepsItsOwnChoicesAcrossOtherProbes() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let workspace = UUID()
    let commands = HarnessAgyConversationCommands()
    let model = "gemini-y"
    var command = commands.first
    let source = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
      folder: { "" },
      probeSource: {
        runtime.probeSource(for: $0, workspaceId: workspace, customAdapterCommand: command)
      })
    func fetch(_ target: String, _ value: String) {
      let options = HarnessEffortCandidates(
        options: [.init(value: value, detail: nil)], recommended: nil)
      models.outcomes.set([
        .agy: .fetched(
          choice: .init(
            configId: "model", currentValue: "", options: [.init(value: model, name: model)]),
          origin: .cliModels, efforts: [model: options])
      ])
      Support.awaitMainVoid {
        _ = await runtime.modelProbeStore.fetchModels(
          for: .agy, customAdapterCommand: target, condition: .always)
      }
    }
    fetch(commands.first, "low")
    let editor = HarnessDefaultEffortEditor(
      kind: .agy, model: model, source: source, localization: LocalizationStore(language: .ja))
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["low"])
    fetch(commands.second, "medium")
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["low"])
    runtime.effortCatalog.record(
      .reported(
        kind: .agy, model: "other", effort: nil, connectedAt: .now, source: source.target(for: .agy)
      ))
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["low"])
    fetch(commands.first, "high")
    fetch(commands.second, "medium")
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["high"])
    command = commands.second
    XCTAssertEqual(editor.content.rows.compactMap(\.value), [])
  }

  func testEnglishAgyEffortFailureInDraftAndDefaults() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    models.outcomes.set([.agy: .unavailable(L10n.string(.harnessModelProbeUnknownTarget, .ja))])
    let wc = try agyWindow("./bin/agy acp")
    defer { wc.session.finalizeHarnessForTermination() }
    let (body, stream) = try launchDraft(in: wc)
    let model = "gemini-x"
    body.updateFreshDraft { $0.select(kind: .agy, model: model) }
    let source = try XCTUnwrap(stream.efforts)
    let english = LocalizationStore(language: .en)
    let draft = try XCTUnwrap(
      HarnessEffortPaletteModel(
        workspaceId: wc.current.id, tabId: 1, target: .draft(stream: stream, efforts: source),
        localization: english))
    let editor = HarnessDefaultEffortEditor(
      kind: .agy, model: model, source: source, localization: english)
    let message = L10n.string(.harnessModelProbeUnknownTarget, .en)
    pumpMain(
      until: {
        guard case .failure = draft.content.notice, case .failure = editor.content.notice else {
          return false
        }
        return true
      }, "下書きと既定値の取得結果")
    XCTAssertEqual(draft.content.notice, .failure(message))
    XCTAssertEqual(editor.content.notice, .failure(message))
  }
}
