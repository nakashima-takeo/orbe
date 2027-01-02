import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  private func makeAgyWrapperCommand(name: String, extra: String = "") throws -> String {
    let dir = TestScratch.caseDir.appendingPathComponent("agy-wrap-\(name)", isDirectory: true)
    let exec = try AdapterSupport.makeExecutable(
      in: dir, name: "agy",
      body: "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy \(extra) \"$@\"\n"
    )
    return "\(ShellWord.quoted(exec.path)) acp"
  }

  func testGlobalAgyCommandRoundTripExpiresConversationCacheReportsAndOpeningEffort() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let cmdA = try makeAgyWrapperCommand(name: "roundtrip-a")
    let cmdB = try makeAgyWrapperCommand(name: "roundtrip-b")
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = cmdA
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "a", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let runtime = wc.harnessRuntime
    let wsA = wc.workspaces[0]
    let connSource = HarnessProbeSource(
      kind: .agy, workspaceId: nil, customAdapterCommand: cmdA,
      agyModels: runtime.probeSource(for: .agy, workspaceId: wsA.id).agyModels)
    let oldChoice = HarnessModelChoice(
      configId: "model", currentValue: "gemini-old",
      options: [.init(value: "gemini-old", name: "Old")])
    wc.harnessHubRegistry.recordSessionModelChoice(oldChoice, from: connSource)
    let oldReported = HarnessReportedEffort([
      HarnessACPConfigOption(
        id: "effort", name: "Effort", category: "thought_level", currentValue: "low",
        options: [.init(value: "low", name: "Low")])
    ])
    runtime.effortCatalog.record(
      .reported(
        kind: .agy, model: "gemini-old", effort: oldReported, connectedAt: .now, source: connSource)
    )
    runtime.effortCatalog.record(.opened(source: connSource, effort: "low"))

    let beforeCatalog = runtime.modelCatalog(
      settings: runtime.effectiveSettingsForWorkspace(wsA.id), workspaceId: wsA.id)
    XCTAssertTrue(beforeCatalog.entry(for: .agy).hasAuthoritativeCache)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, cmdB), scope: .global)
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, cmdA), scope: .global)

    let afterSource = runtime.probeSource(for: .agy, workspaceId: wsA.id)
    XCTAssertNil(wc.harnessHubRegistry.cachedModelChoice(for: .agy, validFor: afterSource))
    let afterCatalog = runtime.modelCatalog(
      settings: runtime.effectiveSettingsForWorkspace(wsA.id), workspaceId: wsA.id)
    XCTAssertFalse(afterCatalog.entry(for: .agy).hasAuthoritativeCache)
    XCTAssertNil(runtime.effortCatalog.candidates(for: afterSource, model: "gemini-old"))
    XCTAssertNil(runtime.effortCatalog.openingEffort(for: afterSource))

    try assertAgyListModelsAndEffortLoaderRefreshAfterRoundTrip(
      wc: wc, wsA: wsA, models: models)
  }

  private func assertAgyListModelsAndEffortLoaderRefreshAfterRoundTrip(
    wc: WindowController, wsA: Workspace, models: StubHarnessModelProbeProvider
  ) throws {
    let runtime = wc.harnessRuntime
    let refreshedChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [.init(value: "gemini-new", name: "New")])
    let refreshedEfforts: [String: HarnessEffortCandidates] = [
      "gemini-old": .init(
        options: [.init(value: "high", detail: nil)], recommended: "high", isFetched: true),
      "gemini-new": .init(
        options: [.init(value: "medium", detail: nil), .init(value: "high", detail: nil)],
        recommended: "high", isFetched: true),
    ]
    models.outcomes.set([
      .agy: .fetched(choice: refreshedChoice, origin: .cliModels, efforts: refreshedEfforts)
    ])
    models.calls.set([])
    let effortSource = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
      folder: { self.repo.root },
      probeSource: { kind in runtime.probeSource(for: kind, workspaceId: wsA.id) })
    let loader = HarnessEffortLoader(
      kind: .agy, model: "gemini-old", source: effortSource, localization: wc.localization)
    XCTAssertEqual(loader.fetch, .running)
    pumpMain(until: { loader.fetch == .finished })
    XCTAssertEqual(models.calls.get().count, 1)
    XCTAssertNil(loader.cliSetting)
    XCTAssertEqual(
      runtime.effortCatalog.candidates(
        for: runtime.probeSource(for: .agy, workspaceId: wsA.id), model: "gemini-old"
      )?.options.map(\.value), ["high"])

    models.calls.set([])
    let json = try Support.awaitMain {
      try await runtime.listModels(
        .init(cli: .agy, refresh: true), workspaceId: wsA.id, currentHub: nil)
    }
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    let agyEntry = try XCTUnwrap(root["clis"]?.arrayValue?.first)
    XCTAssertEqual(agyEntry["models"]?.arrayValue?.map { $0["id"] }, [.string("gemini-new")])
    XCTAssertEqual(models.calls.get().count, 1)
  }

  func testGlobalCommandChangePreventsCacheRevivalForNewAndClearedOverrideWorkspaces() throws {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let dirs = try ["b", "c", "keep"].map { name -> URL in
      let dir = TestScratch.caseDir.appendingPathComponent("ws-revival-\(name)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      return dir
    }
    let (cmdA, cmdB, cmdX) = (
      try makeAgyWrapperCommand(name: "revival-a"),
      try makeAgyWrapperCommand(name: "revival-b"),
      try makeAgyWrapperCommand(name: "revival-x")
    )
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = cmdA
    var overrideB = SettingsLayer()
    overrideB[SettingKeys.harnessAdapterCommandAgy] = cmdX
    var overrideKeep = SettingsLayer()
    overrideKeep[SettingKeys.harnessAdapterCommandAgy] = cmdA

    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "a", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(
          name: "b", rootPath: dirs[0].path, activeTab: 0, tabs: [], settingsOverride: overrideB),
        WorkspaceState(
          name: "keep", rootPath: dirs[2].path, activeTab: 0, tabs: [],
          settingsOverride: overrideKeep),
      ], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try assertNoCacheRevivalAfterGlobalChange(
      wc: wc, models: models, dirC: dirs[1].path, cmdA: cmdA, cmdB: cmdB)
  }

  private func assertNoCacheRevivalAfterGlobalChange(
    wc: WindowController, models: StubHarnessModelProbeProvider,
    dirC: String, cmdA: String, cmdB: String
  ) throws {
    let runtime = wc.harnessRuntime
    let (wsA, wsB, wsKeep) = (wc.workspaces[0], wc.workspaces[1], wc.workspaces[2])
    let oldChoice = HarnessModelChoice(
      configId: "model", currentValue: "gemini-old",
      options: [.init(value: "gemini-old", name: "Old")])
    let oldEfforts: [String: HarnessEffortCandidates] = [
      "gemini-old": .init(
        options: [.init(value: "low", detail: nil)], recommended: "low", isFetched: true)
    ]
    models.outcomes.set([
      .agy: .fetched(choice: oldChoice, origin: .cliModels, efforts: oldEfforts)
    ])
    let sourceA = runtime.probeSource(for: .agy, workspaceId: wsA.id)
    _ = try Support.awaitMain {
      await runtime.modelProbeStore.fetchModels(from: sourceA, condition: .always)
    }
    runtime.effortCatalog.record(.opened(source: sourceA, effort: "low"))
    XCTAssertEqual(wc.harnessHubRegistry.cachedModelChoice(for: .agy, validFor: sourceA), oldChoice)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, cmdB), scope: .global)
    let wsCId = try XCTUnwrap(wc.session.createWorkspace(name: "c", rootPath: dirC))
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, nil), scope: .workspace, target: wsB)
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, cmdA), scope: .global)

    for wsId in [wsA.id, wsB.id, wsCId] {
      let source = runtime.probeSource(for: .agy, workspaceId: wsId)
      XCTAssertNil(wc.harnessHubRegistry.cachedModelChoice(for: .agy, validFor: source))
      XCTAssertTrue(runtime.effortCatalog.fetchedCandidates(for: source).isEmpty)
      XCTAssertNil(runtime.effortCatalog.openingEffort(for: source))
    }
    let keepSource = runtime.probeSource(for: .agy, workspaceId: wsKeep.id)
    XCTAssertEqual(
      wc.harnessHubRegistry.cachedModelChoice(for: .agy, validFor: keepSource), oldChoice)
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(for: keepSource)["gemini-old"]?.recommended, "low")
    XCTAssertEqual(runtime.effortCatalog.openingEffort(for: keepSource), "low")
  }
}
