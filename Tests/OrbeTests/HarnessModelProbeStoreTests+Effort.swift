import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelProbeStoreTests {
  func testConnectionsAndFetchesCompleteEachOthersEffortCandidates() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    let codex = runtime.probeSource(for: .codex, workspaceId: nil, customAdapterCommand: nil)
    let otherCodex = runtime.probeSource(
      for: .codex, workspaceId: nil, customAdapterCommand: "other-codex")
    let claude = runtime.probeSource(for: .claude, workspaceId: nil, customAdapterCommand: nil)
    catalog.recordFetched(
      [
        "a": candidates(["low", "high"], recommended: "low"),
        "b": candidates(["high"], recommended: "high"),
      ], for: .codex, startedAt: .now, source: codex)

    catalog.record(
      .reported(
        kind: .codex, model: "a", effort: reported([("low", "速い"), ("max", nil)]),
        connectedAt: .now, source: codex))
    XCTAssertEqual(
      catalog.candidates(for: codex, model: "a"),
      candidates(["low", "max"], details: ["low": "速い"], recommended: "low"),
      "接続の報告は選択肢と説明を更新し、推奨値を保つ")
    XCTAssertEqual(
      catalog.candidates(for: codex, model: "b"), candidates(["high"], recommended: "high"))

    catalog.recordFetched(
      ["a": candidates(["low", "ultra"], recommended: "ultra")], for: .codex, startedAt: .now,
      source: codex)
    XCTAssertEqual(
      catalog.candidates(for: codex, model: "a"),
      candidates(["low", "ultra"], details: ["low": "速い"], recommended: "ultra"),
      "取得は選択肢と推奨値を更新し、同一実行先の説明を保つ")
    catalog.recordFetched(
      ["a": candidates(["low", "ultra"], recommended: "ultra")], for: .codex, startedAt: .now,
      source: otherCodex)
    XCTAssertNil(
      catalog.candidates(for: otherCodex, model: "a")?.options.option("low")?.detail,
      "別実行先の説明文は混入させない")

    catalog.record(
      .reported(
        kind: .claude, model: "c", effort: reported([("default", nil), ("high", nil)]),
        connectedAt: .now, source: claude))
    XCTAssertEqual(
      catalog.candidates(for: claude, model: "c"), candidates(["high"], isFetched: false),
      "claude の default は送っても CLI の設定へ戻らないので選ばせない")
  }

  func testConnectionStartedBeforeTheLatestFetchOnlyAddsMissingDetails() {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    let codex = runtime.probeSource(for: .codex, workspaceId: nil, customAdapterCommand: nil)
    let effort = reported([("low", "速い"), ("high", nil)])
    let connectedBefore = ContinuousClock.now
    let fetchedAt = connectedBefore.advanced(by: .milliseconds(1))
    catalog.recordFetched(
      ["a": candidates(["low", "max"], recommended: "max")], for: .codex, startedAt: fetchedAt,
      source: codex)

    catalog.record(
      .reported(
        kind: .codex, model: "a", effort: effort, connectedAt: connectedBefore, source: codex))
    XCTAssertEqual(
      catalog.candidates(for: codex, model: "a"),
      candidates(["low", "max"], details: ["low": "速い"], recommended: "max"))

    let newerConnected = fetchedAt.advanced(by: .milliseconds(1))
    let latestConnected = newerConnected.advanced(by: .milliseconds(1))
    catalog.record(
      .reported(
        kind: .codex, model: "a", effort: reported([("low", nil), ("ultra", nil)]),
        connectedAt: latestConnected, source: codex))
    XCTAssertEqual(
      catalog.candidates(for: codex, model: "a"),
      candidates(["low", "ultra"], details: ["low": "速い"], recommended: nil))

    catalog.record(
      .reported(
        kind: .codex, model: "a",
        effort: reported([("low", nil), ("ultra", "最上位"), ("high", nil)]),
        connectedAt: newerConnected, source: codex))
    XCTAssertEqual(
      catalog.candidates(for: codex, model: "a"),
      candidates(["low", "ultra"], details: ["low": "速い", "ultra": "最上位"], recommended: nil),
      "新接続より古い接続の再報告は選択肢を巻き戻さず説明文のみ補完する")
  }

  func testConversationOnAnotherCommandDoesNotMixDetailsIntoFetchedEfforts() {
    let catalog = HarnessEffortCatalog()
    let targetA = HarnessProbeSource(kind: .agy, customAdapterCommand: "a acp")
    let targetB = HarnessProbeSource(kind: .agy, customAdapterCommand: "b acp")
    catalog.recordFetched(
      ["a": candidates(["low", "max"])], for: .agy, startedAt: .now, source: targetA)
    let effort = reported([("low", "速い"), ("high", nil)])

    catalog.record(
      .reported(kind: .agy, model: "a", effort: effort, connectedAt: .now, source: targetB))
    XCTAssertEqual(
      catalog.fetchedCandidates(for: targetA)["a"], candidates(["low", "max"]))
    XCTAssertEqual(
      catalog.candidates(for: targetB, model: "a"),
      candidates(["low", "high"], details: ["low": "速い"], isFetched: false))
    XCTAssertNil(catalog.fetchedCandidates(for: targetB)["a"])

    catalog.record(
      .reported(kind: .agy, model: "a", effort: effort, connectedAt: .now, source: targetA))
    XCTAssertEqual(
      catalog.fetchedCandidates(for: targetA)["a"],
      candidates(["low", "max"], details: ["low": "速い"]))
    XCTAssertEqual(
      catalog.candidates(for: targetA, model: "a"),
      candidates(["low", "high"], details: ["low": "速い"], isFetched: false))
  }

  func testAnOlderConnectionCannotRemoveTheEffortsOfANewerConnection() {
    let catalog = HarnessEffortCatalog()
    let source = HarnessProbeSource(kind: .agy, customAdapterCommand: "a acp")
    let before = ContinuousClock.now
    let fetchedAt = before.advanced(by: .milliseconds(1))
    let newer = fetchedAt.advanced(by: .milliseconds(1))
    catalog.recordFetched(
      ["a": candidates(["low"])], for: .agy, startedAt: fetchedAt, source: source)
    catalog.record(
      .reported(
        kind: .agy, model: "a", effort: reported([("high", nil)]),
        connectedAt: newer, source: source))
    catalog.record(
      .reported(
        kind: .agy, model: "a", effort: reported([("low", "速い")]),
        connectedAt: before, source: source))
    XCTAssertEqual(catalog.candidates(for: source, model: "a")?.options.map(\.value), ["high"])
    XCTAssertEqual(catalog.fetchedCandidates(for: source)["a"]?.options.first?.detail, "速い")
  }

  func testAgyRecordFetchedPreservesConversationReportedEfforts() {
    let catalog = HarnessEffortCatalog()
    let source = HarnessProbeSource(kind: .agy, customAdapterCommand: "a acp")
    catalog.record(
      .reported(
        kind: .agy, model: "gemini-x",
        effort: reported([("low", "速い"), ("high", "高精度")]),
        connectedAt: .now, source: source))
    catalog.recordFetched(
      ["gemini-x": candidates([])], for: .agy, startedAt: .now, source: source)
    XCTAssertEqual(
      catalog.candidates(for: source, model: "gemini-x"),
      candidates(["low", "high"], details: ["low": "速い", "high": "高精度"], isFetched: false))
    XCTAssertEqual(catalog.fetchedCandidates(for: source)["gemini-x"]?.options, [])
  }

  func testOnlyTheModelsInTheLatestFetchStayFetchedUntilTheAdapterIsReplaced() {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    let codex = runtime.probeSource(for: .codex, workspaceId: nil, customAdapterCommand: nil)
    let claude = runtime.probeSource(for: .claude, workspaceId: nil, customAdapterCommand: nil)
    let details = ["low": "速い"]
    let a = candidates(["low"], details: details)
    let b = candidates(["high"], recommended: "high")
    let unsupported = candidates([])
    catalog.recordFetched(
      ["a": a, "b": b, "c": unsupported], for: .codex, startedAt: .now, source: codex)
    catalog.recordFetched(
      ["b": b, "c": unsupported], for: .claude, startedAt: .now, source: claude)

    catalog.recordFetched(["a": a, "c": unsupported], for: .codex, startedAt: .now, source: codex)
    XCTAssertEqual(catalog.fetchedCandidates(for: codex), ["a": a, "c": unsupported])
    XCTAssertNil(catalog.candidates(for: codex, model: "b"))

    runtime.invalidateAdapterConfiguration(for: .codex)
    let nextCodex = runtime.probeSource(for: .codex, workspaceId: nil, customAdapterCommand: nil)
    XCTAssertTrue(catalog.fetchedCandidates(for: nextCodex).isEmpty)
    XCTAssertNil(catalog.candidates(for: nextCodex, model: "a"))
    XCTAssertEqual(catalog.fetchedCandidates(for: claude), ["b": b, "c": unsupported])
  }

  func testForcedFetchUpdatesEffortsButKeepsTheModelsOfARunningConversation() throws {
    let runtime = openRuntime()
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let catalog = runtime.effortCatalog
    let claude = runtime.probeSource(for: .claude, workspaceId: nil, customAdapterCommand: nil)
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
      [HarnessEffortTestCase.small: latest], for: .claude, startedAt: beforeConversation,
      source: claude)
    hub.submitHuman("!effort-update low")
    HarnessEngineTestSupport.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(
      catalog.candidates(for: claude, model: HarnessEffortTestCase.small)?.options.map(\.value),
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
      catalog.candidates(for: claude, model: HarnessEffortTestCase.small), latest,
      "取得より前から動いている会話の報告では戻らない")
  }

  func testEffortRecheckUsesTheCallingWorkspaceAfterAnotherProbeFinishes() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let (workspace, other, model) = (UUID(), UUID(), "gemini-3-pro")
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = id == workspace ? "a acp" : "b acp"
      return EffectiveSettings(settings)
    }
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
        HarnessEngineTestSupport.awaitMain { await probe(.agy, .always, id, nil) })
      return response.validated(for: runtime.probeSource(for: .agy, workspaceId: id))
    }
    let policy = HarnessFallbackFixtures.policy(sources: [
      .agy: .custom(command: "a acp", answersModelProbe: true)
    ])
    let request = HarnessJobLaunchRequest(
      explicitKind: .agy, explicitModel: model, explicitEffort: "max", globalChain: [],
      fallbackKind: .agy, fallbackModel: nil, lastManualModel: nil, policy: policy)
    func resolve(_ result: HarnessModelProbeResult?) -> HarnessJobLaunchResolution {
      let source = runtime.probeSource(for: .agy, workspaceId: workspace)
      return HarnessFallbackResolver.resolveJobLaunch(
        request, modelOptions: { _ in HarnessFallbackFixtures.cachedOptions([model]) },
        effortCandidates: { _, requestedModel in
          runtime.effortCatalog.fetchedCandidates(for: source)[requestedModel]
        },
        probe: result)
    }
    _ = try fetch(other, efforts: ["low"])
    let wsSource = runtime.probeSource(for: .agy, workspaceId: workspace)
    runtime.effortCatalog.recordFetched(
      [model: candidates(["low"])], for: .agy, startedAt: .now, source: wsSource)
    XCTAssertEqual(resolve(nil), .needsModelProbe(kind: .agy, condition: .always))
    let confirmed = try fetch(workspace, efforts: ["low", "max"])
    let later = try fetch(other, efforts: ["low"])
    XCTAssertEqual(provider.calls.get().map(\.command), ["b acp", "a acp", "b acp"])
    let otherSource = runtime.probeSource(for: .agy, workspaceId: other)
    XCTAssertEqual(
      runtime.effortCatalog.candidates(for: otherSource, model: model)?.options.map(\.value),
      ["low"])
    XCTAssertEqual(
      runtime.effortCatalog.candidates(for: wsSource, model: model)?.options.map(\.value),
      ["low", "max"])
    guard case .launch(let target) = resolve(confirmed) else {
      return XCTFail("再取得で確認した effort の起動が拒否されました。")
    }
    XCTAssertEqual(target.effort?.effort, "max")
    XCTAssertEqual(
      resolve(later),
      .explicitEffortUnavailable(
        HarnessUnavailableEffort(kind: .agy, model: model, effort: "max", selectable: ["low"])))
  }

  func reported(_ values: [(value: String, detail: String?)]) -> HarnessReportedEffort? {
    HarnessReportedEffort([
      HarnessACPConfigOption(
        id: "effort", name: "effort", category: "thought_level", currentValue: values[0].value,
        options: values.map {
          HarnessACPSelectOption(value: $0.value, name: $0.value, description: $0.detail)
        })
    ])
  }

  func candidates(
    _ values: [String], details: [String: String] = [:], recommended: String? = nil,
    isFetched: Bool = true
  ) -> HarnessEffortCandidates {
    HarnessEffortCandidates(
      options: values.map { HarnessEffortOption(value: $0, detail: details[$0]) },
      recommended: recommended, isFetched: isFetched)
  }
}
