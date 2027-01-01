import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelProbeStoreTests {
  func testConnectionsAndFetchesCompleteEachOthersEffortCandidates() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    catalog.recordFetched(
      [
        "a": candidates(["low", "high"], recommended: "low"),
        "b": candidates(["high"], recommended: "high"),
      ], for: .codex, startedAt: .now)

    catalog.record(
      .reported(
        kind: .codex, model: "a", effort: reported([("low", "速い"), ("max", nil)]),
        connectedAt: .now))
    XCTAssertEqual(
      catalog.candidates(for: .codex, model: "a"),
      candidates(["low", "max"], details: ["low": "速い"], recommended: "low"),
      "接続の報告は選択肢と説明を更新し、推奨値を保つ")
    XCTAssertEqual(
      catalog.candidates(for: .codex, model: "b"), candidates(["high"], recommended: "high"))

    catalog.recordFetched(
      ["a": candidates(["low", "ultra"], recommended: "ultra")], for: .codex, startedAt: .now)
    XCTAssertEqual(
      catalog.candidates(for: .codex, model: "a"),
      candidates(["low", "ultra"], details: ["low": "速い"], recommended: "ultra"),
      "取得は選択肢と推奨値を更新し、説明を保つ")

    catalog.record(
      .reported(
        kind: .claude, model: "c", effort: reported([("default", nil), ("high", nil)]),
        connectedAt: .now))
    XCTAssertEqual(
      catalog.candidates(for: .claude, model: "c"), candidates(["high"], isFetched: false),
      "claude の default は送っても CLI の設定へ戻らないので選ばせない")

    XCTAssertEqual(
      HarnessEffortCatalog(store: runtime.conversationStore).candidates, catalog.candidates)
  }

  func testConnectionStartedBeforeTheLatestFetchOnlyAddsMissingDetails() {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    let effort = reported([("low", "速い"), ("high", nil)])
    let connectedBefore = ContinuousClock.now
    catalog.recordFetched(
      ["a": candidates(["low", "max"], recommended: "max")], for: .codex, startedAt: .now)

    catalog.record(
      .reported(kind: .codex, model: "a", effort: effort, connectedAt: connectedBefore))
    XCTAssertEqual(
      catalog.candidates(for: .codex, model: "a"),
      candidates(["low", "max"], details: ["low": "速い"], recommended: "max"))

    catalog.record(.reported(kind: .codex, model: "a", effort: effort, connectedAt: .now))
    XCTAssertEqual(
      catalog.candidates(for: .codex, model: "a"),
      candidates(["low", "high"], details: ["low": "速い"]))
  }

  func testConversationOnAnotherCommandOnlyAddsMissingDetailsToFetchedEfforts() {
    let catalog = HarnessEffortCatalog()
    catalog.recordFetched(
      ["a": candidates(["low", "max"])], for: .agy, startedAt: .now,
      source: .init(kind: .agy, customAdapterCommand: "a acp"))
    let effort = reported([("low", "速い"), ("high", nil)])
    for command in ["b acp", "a acp"] {
      catalog.record(
        .reported(
          kind: .agy, model: "a", effort: effort, connectedAt: .now,
          source: .init(kind: .agy, customAdapterCommand: command)))
      XCTAssertEqual(
        catalog.candidates(for: .agy, model: "a"),
        candidates(["low", "max"], details: ["low": "速い"]),
        command)
      let target = HarnessProbeSource(kind: .agy, customAdapterCommand: command)
      XCTAssertEqual(
        catalog.candidates(for: target, model: "a"),
        candidates(["low", "high"], details: ["low": "速い"], isFetched: false))
      XCTAssertEqual(
        catalog.fetchedCandidates(for: target)["a"]?.options.map(\.value),
        command == "a acp" ? ["low", "max"] : nil)
    }
  }

  func testAnOlderConnectionCannotRemoveTheEffortsOfANewerConnection() {
    let catalog = HarnessEffortCatalog()
    let source = HarnessProbeSource(kind: .agy, customAdapterCommand: "a acp")
    let before = ContinuousClock.now
    catalog.recordFetched(["a": candidates(["low"])], for: .agy, startedAt: .now, source: source)
    catalog.record(
      .reported(
        kind: .agy, model: "a", effort: reported([("high", nil)]),
        connectedAt: .now, source: source))
    catalog.record(
      .reported(
        kind: .agy, model: "a", effort: reported([("low", "速い")]),
        connectedAt: before, source: source))
    XCTAssertEqual(catalog.candidates(for: source, model: "a")?.options.map(\.value), ["high"])
    XCTAssertEqual(catalog.fetchedCandidates(for: source)["a"]?.options.first?.detail, "速い")
  }

  func testOnlyTheModelsInTheLatestFetchStayFetchedUntilTheAdapterIsReplaced() {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    let details = ["low": "速い"]
    let a = candidates(["low"], details: details)
    let b = candidates(["high"], recommended: "high")
    let unsupported = candidates([])
    catalog.recordFetched(["a": a, "b": b, "c": unsupported], for: .codex, startedAt: .now)
    catalog.recordFetched(["b": b, "c": unsupported], for: .claude, startedAt: .now)

    catalog.recordFetched(["a": a, "c": unsupported], for: .codex, startedAt: .now)
    let unfetchedB = candidates(["high"], recommended: "high", isFetched: false)
    XCTAssertEqual(catalog.candidates[.codex], ["a": a, "b": unfetchedB, "c": unsupported])

    runtime.invalidateAdapterConfiguration(for: .codex)
    XCTAssertEqual(
      catalog.candidates,
      [
        .codex: ["a": candidates(["low"], details: details, isFetched: false), "b": unfetchedB],
        .claude: ["b": b, "c": unsupported],
      ], "effort を変えられないという情報は、入れ替え前のアダプタのものなので残さない")
    XCTAssertEqual(
      HarnessEffortCatalog(store: runtime.conversationStore).candidates, catalog.candidates)
  }

  func testForcedFetchUpdatesEffortsButKeepsTheModelsOfARunningConversation() throws {
    let runtime = openRuntime()
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let catalog = runtime.effortCatalog
    let beforeConversation = ContinuousClock.now
    let hub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          kind: .claude,
          launcher: HarnessEngineTestSupport.fakeLauncher(defaultArgs: [
            "--efforts-json", HarnessEffortTestCase.bothModels,
          ])))
    }
    let models = try XCTUnwrap(hub.modelChoice())
    let latest = candidates(["low", "ultra"], recommended: "ultra")
    let other = HarnessModelChoice(
      configId: "model", currentValue: "other",
      options: [HarnessACPSelectOption(value: "other", name: "other")])
    provider.outcomes.set([
      .claude: .fetched(
        choice: other, origin: .acp, efforts: [HarnessEffortTestCase.small: latest])
    ])

    catalog.recordFetched(
      [HarnessEffortTestCase.small: latest], for: .claude, startedAt: beforeConversation)
    hub.submitHuman("!effort-update low")
    HarnessEngineTestSupport.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(
      catalog.candidates(for: .claude, model: HarnessEffortTestCase.small)?.options.map(\.value),
      ["low", "medium", "high", "xhigh"], "取得より後に始めた会話の報告は候補に反映される")

    let result = try HarnessEngineTestSupport.awaitMain {
      await runtime.modelProbeStore.fetchModels(for: .claude, condition: .always)
    }
    XCTAssertEqual(
      result, .fetched(other, efforts: [HarnessEffortTestCase.small: latest]))
    XCTAssertEqual(provider.calls.get().count, 1)
    XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: .claude), models)

    hub.submitHuman("!effort-update low")
    HarnessEngineTestSupport.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(
      catalog.candidates(for: .claude, model: HarnessEffortTestCase.small), latest,
      "取得より前から動いている会話の報告では戻らない")
  }

  func testEffortRecheckUsesTheCallingWorkspaceAfterAnotherProbeFinishes() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let workspace = UUID()
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = id == workspace ? "a acp" : "b acp"
      return EffectiveSettings(settings)
    }
    let model = "gemini-3-pro"
    let choice = HarnessModelChoice(
      configId: "model", currentValue: "", options: [.init(value: model, name: model)])
    let probe = try XCTUnwrap(runtime.hubRegistry.agentModelOptionsProbe)
    func fetch(_ id: UUID, efforts: [String]) throws -> HarnessModelProbeResult {
      provider.outcomes.set([
        .agy: .fetched(
          choice: choice, origin: .cliModels,
          efforts: [model: candidates(efforts, isFetched: false)])
      ])
      let response = try XCTUnwrap(
        HarnessEngineTestSupport.awaitMain { await probe(.agy, .always, id) })
      return response.validated(for: runtime.probeSource(for: .agy, workspaceId: id))
    }
    let policy = HarnessFallbackFixtures.policy(sources: [
      .agy: .custom(command: "a acp", answersModelProbe: true)
    ])
    let request = HarnessJobLaunchRequest(
      explicitKind: .agy, explicitModel: model, explicitEffort: "max", globalChain: [],
      fallbackKind: .agy, fallbackModel: nil, lastManualModel: nil, policy: policy)
    func resolve(_ result: HarnessModelProbeResult?) -> HarnessJobLaunchResolution {
      HarnessFallbackResolver.resolveJobLaunch(
        request, modelOptions: { _ in HarnessFallbackFixtures.cachedOptions([model]) },
        effortCandidates: { runtime.effortCatalog.candidates(for: $0, model: $1) },
        probe: result)
    }
    let other = UUID()
    _ = try fetch(other, efforts: ["low"])
    XCTAssertEqual(resolve(nil), .needsModelProbe(kind: .agy, condition: .always))
    let confirmed = try fetch(workspace, efforts: ["low", "max"])
    let later = try fetch(other, efforts: ["low"])
    XCTAssertEqual(provider.calls.get().map(\.command), ["b acp", "a acp", "b acp"])
    XCTAssertEqual(
      runtime.effortCatalog.candidates(for: .agy, model: model)?.options.map(\.value), ["low"])
    guard case .launch(let target) = resolve(confirmed) else {
      return XCTFail("再取得で確認した effort の起動が拒否されました。")
    }
    XCTAssertEqual(target.effort?.effort, "max")
    XCTAssertEqual(
      resolve(later),
      .explicitEffortUnavailable(
        HarnessUnavailableEffort(kind: .agy, model: model, effort: "max", selectable: ["low"])))
  }

  func testCLISettingIsReadOnlyWhereTheCLIMayBeLaunched() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    provider.cliEfforts.set(["m": "high", "none": "high"])
    let folders = try ["trusted", "untrusted"].map { name in
      let folder = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder.path
    }
    let (trusted, untrusted) = (folders[0], folders[1])
    try HarnessEngineTestSupport.trust(trusted, in: runtime.configStore)
    for kind in HarnessAgentKind.allCases {
      runtime.effortCatalog.recordFetched(
        ["m": candidates(["low", "high"]), "none": candidates([])], for: kind, startedAt: .now)
    }
    func setting(_ kind: HarnessAgentKind, _ model: String = "m", in folder: String) throws
      -> String?
    {
      try HarnessEngineTestSupport.awaitMain {
        await store.fetchCLIEffort(for: kind, model: model, folder: folder)
      }
    }

    XCTAssertEqual(try setting(.claude, in: trusted), "high")
    XCTAssertNil(try setting(.claude, in: untrusted))
    XCTAssertNil(try setting(.claude, "none", in: trusted), "effort を変えられないモデル")
    XCTAssertNil(try setting(.agy, in: trusted), "agy は会話を開くまで分からない")
    runtime.effortCatalog.record(
      .opened(
        source: runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: nil),
        effort: "low"))
    XCTAssertEqual(try setting(.agy, in: untrusted), "low", "agy では CLI を起動しない")

    store.isAdapterMutating = { $0 == .codex }
    XCTAssertNil(try setting(.codex, in: trusted), "アダプタの変更中")
    store.markTerminating()
    XCTAssertNil(try setting(.claude, in: trusted), "アプリの終了中")
  }

  func testCLIDoesNotStartWhenTheFolderLosesTrustWhileItsCommandIsResolved() throws {
    let requests = HarnessRequestLog()
    let isResolving = LockedBox(false)
    let release = DispatchSemaphore(value: 0)
    let resolvePath: @Sendable () -> String = {
      isResolving.set(true)
      _ = release.wait(timeout: .now() + 10)
      return "/usr/bin:/bin"
    }
    HarnessModelProbeProviderFactory.makeOverride = {
      HarnessStandaloneModelProbeProvider(
        adapterResolver: HarnessAdapterResolver(adaptersFolder: { nil }), pathProvider: resolvePath,
        timeout: 10)
    }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let folder = TestScratch.caseDir.path
    try HarnessEngineTestSupport.trust(folder, in: runtime.configStore)
    let command =
      ([HarnessTestSupport.fakeACPPath] + requests.launchArguments
      + ["--efforts-json", HarnessEffortTestCase.bothModels, "--cli-effort", "high"])
      .map { "'\($0)'" }.joined(separator: " ")

    for isRevoked in [false, true] {
      requests.clear()
      isResolving.set(false)
      let setting = Task { @MainActor in
        await runtime.modelProbeStore.fetchCLIEffort(
          for: .claude, model: HarnessEffortTestCase.large, folder: folder,
          customAdapterCommand: .some(command))
      }
      pumpMain(until: { isResolving.get() }, "コマンドの解決の開始")
      if isRevoked {
        let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: folder))
        XCTAssertTrue(try runtime.configStore.revokeRepositoryTrust(scope: target.scope))
      }
      release.signal()

      let value = try HarnessEngineTestSupport.awaitMain { await setting.value }
      XCTAssertEqual(value, isRevoked ? nil : "high")
      XCTAssertEqual(requests.sent, isRevoked ? [] : ["initialize", "session/options"])
    }
  }

  private func reported(_ values: [(value: String, detail: String?)]) -> HarnessReportedEffort? {
    HarnessReportedEffort([
      HarnessACPConfigOption(
        id: "effort", name: "effort", category: "thought_level", currentValue: values[0].value,
        options: values.map {
          HarnessACPSelectOption(value: $0.value, name: $0.value, description: $0.detail)
        })
    ])
  }

  private func candidates(
    _ values: [String], details: [String: String] = [:], recommended: String? = nil,
    isFetched: Bool = true
  ) -> HarnessEffortCandidates {
    HarnessEffortCandidates(
      options: values.map { HarnessEffortOption(value: $0, detail: details[$0]) },
      recommended: recommended, isFetched: isFetched)
  }
}

extension HarnessModelProbeStoreTests {
  func testOlderEffortReportAfterAnotherCommandOnlySuppliesDescriptions() {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    let commands = HarnessAgyConversationCommands()
    let a = runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: commands.first)
    let b = runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: commands.second)
    let first = ContinuousClock.now
    catalog.recordFetched(["x": candidates(["low"])], for: .agy, startedAt: .now, source: a)
    let editor = HarnessDefaultEffortEditor(
      kind: .agy, model: "x",
      source: .init(
        configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
        folder: { "" }, probeSource: { _ in a }),
      localization: LocalizationStore(language: .ja))
    catalog.record(
      .reported(
        kind: .agy, model: "x", effort: reported([("high", nil)]),
        connectedAt: .now, source: a))
    catalog.recordFetched(["x": candidates(["medium"])], for: .agy, startedAt: .now, source: b)
    catalog.record(
      .reported(
        kind: .agy, model: "x", effort: reported([("low", nil), ("high", "詳細")]),
        connectedAt: first, source: a))
    XCTAssertEqual(editor.content.rows.compactMap(\.value), ["high"])
    XCTAssertEqual(editor.content.rows.first { $0.value == "high" }?.detail, "詳細")
    XCTAssertEqual(catalog.candidates(for: b, model: "x"), candidates(["medium"]))
  }
}
