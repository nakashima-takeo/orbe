import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessListModelsRuntimeTests {
  private typealias Support = HarnessEngineTestSupport

  func makeRuntime(
    workspaceId: UUID, models: StubHarnessModelProbeProvider, usage: StubHarnessUsageProvider
  ) -> HarnessRuntime {
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { usage }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = id == workspaceId ? "a acp" : "b acp"
      return EffectiveSettings(settings)
    }
    return runtime
  }

  func models(_ model: String, effort: String) -> HarnessModelProbeOutcome {
    .fetched(
      choice: .init(
        configId: "model", currentValue: "", options: [.init(value: model, name: model)]),
      origin: .cliModels,
      efforts: [model: .init(options: [.init(value: effort, detail: nil)], recommended: nil)])
  }

  private func list(
    _ runtime: HarnessRuntime, _ workspace: UUID, refresh: Bool = true
  ) -> Task<String, Error> {
    Task { @MainActor in
      try await runtime.listModels(
        .init(cli: .agy, refresh: refresh), workspaceId: workspace, currentHub: nil)
    }
  }

  private func report(_ request: Task<String, Error>) throws -> HarnessJSONValue {
    let json = try Support.awaitMain { try await request.value }
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    return try XCTUnwrap(root["clis"]?.arrayValue?.first)
  }

  func testForcedListKeepsAnEmptyParentModelList() throws {
    let workspace = UUID()
    let provider = StubHarnessModelProbeProvider()
    let runtime = makeRuntime(
      workspaceId: workspace, models: provider, usage: StubHarnessUsageProvider())
    defer { runtime.finalizeForTermination() }
    provider.outcomes.set([.agy: models("gemini-x", effort: "low")])
    let hub = try HarnessHub.makeNew(Support.makeOptions(workspaceId: workspace, kind: .agy))
    for state in [HarnessProcessState.none, .ready] {
      hub.rootSession.process = state
      let request = Task { @MainActor in
        try await runtime.listModels(
          .init(cli: .agy, refresh: true), workspaceId: workspace, currentHub: hub)
      }
      let cli = try report(request)
      XCTAssertEqual(cli["models"], .array([]))
      XCTAssertEqual(cli["modelSource"], .string("none"))
      XCTAssertEqual(
        runtime.hubRegistry.cachedModelChoice(for: .agy)?.options.map(\.value), ["gemini-x"])
    }
    XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", "a acp"])
  }

  private enum ModelArrival {
    case otherCommand
    case sameCommand
    case sameThenOther
    case conversation
  }

  private struct ModelArrivalCase {
    let refresh: Bool
    let arrival: ModelArrival
    let model: String
    let effort: String?
  }

  private static let arrivalCases: [ModelArrivalCase] = [
    .init(refresh: true, arrival: .sameThenOther, model: "gemini-y", effort: "low"),
    .init(refresh: true, arrival: .sameCommand, model: "gemini-y", effort: "low"),
    .init(refresh: true, arrival: .otherCommand, model: "gemini-x", effort: "max"),
    .init(refresh: true, arrival: .conversation, model: "gemini-z", effort: nil),
    .init(refresh: false, arrival: .otherCommand, model: "gemini-x", effort: "max"),
    .init(refresh: false, arrival: .conversation, model: "gemini-z", effort: nil),
    .init(refresh: false, arrival: .sameCommand, model: "gemini-y", effort: "low"),
  ]

  func testListKeepsTheModelsAndEffortsAvailableToItUnlessNewerOnesArrive() throws {
    for item in Self.arrivalCases {
      let workspace = UUID()
      let provider = StubHarnessModelProbeProvider()
      let usage = StubHarnessUsageProvider()
      let runtime = makeRuntime(workspaceId: workspace, models: provider, usage: usage)
      let gate = AsyncGate()
      defer {
        gate.release()
        runtime.finalizeForTermination()
      }
      let own = runtime.probeSource(for: .agy, workspaceId: workspace)
      let other = runtime.probeSource(for: .agy, workspaceId: UUID())
      func fetchModels(from source: HarnessProbeSource) {
        Support.awaitMainVoid { _ = await runtime.probeModels(from: source, condition: .always) }
      }
      let exhausted = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
      usage.outcomes.set([.agy: .loaded(pools: [exhausted], overage: nil)])
      if !item.refresh {
        for model in ["gemini-y", "gemini-x"] {
          provider.outcomes.set([.agy: models(model, effort: "max")])
          fetchModels(from: own)
        }
        provider.outcomes.set([.agy: .failed("応答がありません。")])
        fetchModels(from: own)
      }
      let fetches = item.refresh ? 1 : 3
      provider.outcomes.set([.agy: models("gemini-x", effort: "max")])
      usage.gates.set([gate])
      let request = list(runtime, workspace, refresh: item.refresh)
      let store = runtime.modelProbeStore
      pumpMain(until: {
        gate.hasEntered && store.status(for: own) == .idle
          && runtime.hubRegistry.cachedModelChoice(for: .agy, validFor: own)?.options.map(\.value)
            == ["gemini-x"]
      })
      XCTAssertEqual(provider.calls.get().filter { $0.command == "a acp" }.count, fetches)

      provider.outcomes.set([.agy: models("gemini-y", effort: "low")])
      fetchModels(
        from: item.arrival == .sameCommand || item.arrival == .sameThenOther ? own : other)
      let registry = runtime.hubRegistry
      XCTAssertEqual(registry.cachedModelChoice(for: .agy)?.options.map(\.value), ["gemini-y"])
      if item.arrival == .sameThenOther {
        provider.outcomes.set([.agy: models("gemini-z", effort: "max")])
        fetchModels(from: other)
      }
      if item.arrival == .conversation {
        registry.recordSessionModelChoice(
          .init(
            configId: "model", currentValue: "gemini-z",
            options: [.init(value: "gemini-z", name: "Z")]), from: own)
      }
      gate.release()
      let cli = try report(request)
      let listed = try XCTUnwrap(cli["models"]?.arrayValue)
      XCTAssertEqual(listed.map { $0["id"] }, [.string(item.model)])
      XCTAssertEqual(
        listed.first?["efforts"], item.effort.map { HarnessJSONValue.array([.string($0)]) })
      XCTAssertEqual(listed.first?["exhausted"], .bool(true))
      XCTAssertNil(cli["fetchError"])
    }
  }

  func testListKeepsConfirmedQuotaWhenModelFetchIsInvalidated() throws {
    for (holdModels, invalidate) in [(true, true), (false, true), (false, false)] {
      let workspace = UUID()
      let provider = StubHarnessModelProbeProvider()
      let usage = StubHarnessUsageProvider()
      let runtime = makeRuntime(workspaceId: workspace, models: provider, usage: usage)
      let gate = AsyncGate()
      defer {
        gate.release()
        runtime.finalizeForTermination()
      }
      let model = "gemini-x"
      runtime.hubRegistry.recordSessionModelChoice(
        .init(configId: "model", currentValue: model, options: [.init(value: model, name: model)]),
        from: runtime.probeSource(for: .agy, workspaceId: workspace))
      runtime.effortCatalog.recordFetched(
        [model: .init(options: [.init(value: "medium", detail: nil)], recommended: nil)],
        for: .agy, startedAt: .now)
      let exhausted = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
      usage.outcomes.set([.agy: .loaded(pools: [exhausted], overage: nil)])
      provider.outcomes.set([.agy: models(model, effort: "low")])
      if holdModels { provider.gates.set([gate]) } else { usage.gates.set([gate]) }
      let request = list(runtime, workspace)
      pumpMain(until: {
        guard gate.hasEntered else { return false }
        if holdModels {
          return runtime.usageStore.launchQuotas(agyCommand: "a acp")[.agy]?.state == .loaded
        }
        return runtime.effortCatalog.candidates(
          for: runtime.probeSource(for: .agy, workspaceId: workspace), model: model
        )?.options.first?.value == "low"
      })
      if invalidate {
        runtime.invalidateAdapterConfiguration(
          for: .agy, scope: .workspace(workspace, affectsFront: false))
      }
      gate.release()
      let cli = try report(request)
      XCTAssertEqual(gate.wasCancelled, invalidate)
      let confirmed = holdModels || !invalidate
      if invalidate {
        XCTAssertEqual(cli["models"], .array([]))
        XCTAssertNil(
          runtime.effortCatalog.candidates(
            for: runtime.probeSource(for: .agy, workspaceId: workspace), model: model))
      } else {
        let listed = try XCTUnwrap(cli["models"]?.arrayValue?.first)
        XCTAssertEqual(listed["id"], .string(model))
        XCTAssertEqual(listed["efforts"], .array([.string("low")]))
        XCTAssertEqual(listed["exhausted"], .bool(confirmed))
      }
      XCTAssertEqual(cli["quota"]?["pools"]?.arrayValue?.count, confirmed ? 1 : 0)
      XCTAssertEqual(
        cli["fetchError"], invalidate ? .string(HarnessMessages.modelProbeCancelled) : nil)
    }
  }

  func testListKeepsOnlyTheCallingCommandsUnexpiredQuotaOnFailure() throws {
    let workspace = UUID()
    let provider = StubHarnessModelProbeProvider()
    let usage = StubHarnessUsageProvider()
    let runtime = makeRuntime(workspaceId: workspace, models: provider, usage: usage)
    defer { runtime.finalizeForTermination() }
    runtime.setCustomAdapterCommandProvider { $0 == .agy ? "b acp" : nil }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    provider.outcomes.set([.agy: models("gemini-x", effort: "max")])
    let limit = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
    let expired = HarnessFallbackFixtures.pool("3p", fiveHour: 100, resetsIn: 60)
    usage.outcomes.set([.agy: .loaded(pools: [limit, expired], overage: nil)])
    _ = try report(list(runtime, workspace))
    let available = HarnessFallbackFixtures.pool("gemini", fiveHour: 10, resetsIn: nil)
    usage.outcomes.set([.agy: .loaded(pools: [available], overage: nil)])
    _ = try report(list(runtime, UUID()))
    runtime.usageStore.now = { HarnessFallbackFixtures.now.addingTimeInterval(60) }
    usage.outcomes.set([.agy: .failed])
    let cli = try report(list(runtime, workspace))
    XCTAssertEqual(cli["models"]?.arrayValue?.first?["exhausted"], .bool(true))
    XCTAssertEqual(cli["quota"]?["pools"]?.arrayValue?.count, 1)
    XCTAssertEqual(runtime.usageStore.quota(for: .agy).pools, [available])
    usage.outcomes.set([.agy: .unavailable])
    let unavailable = try report(list(runtime, workspace))
    XCTAssertEqual(unavailable["quota"]?["state"], .string("unavailable"))
    XCTAssertEqual(unavailable["models"]?.arrayValue?.first?["exhausted"], .bool(false))
  }

  func testListRefreshesAgyQuotaByCommandWhileTheSharedDisplayIsFresh() throws {
    let workspace = UUID()
    let other = UUID()
    let provider = StubHarnessModelProbeProvider()
    let usage = StubHarnessUsageProvider()
    let runtime = makeRuntime(workspaceId: workspace, models: provider, usage: usage)
    defer { runtime.finalizeForTermination() }
    let store = runtime.usageStore
    store.customAdapterCommandProvider = { _ in "b acp" }
    var elapsed: TimeInterval = 0
    store.monotonicNow = { elapsed }
    store.now = { HarnessFallbackFixtures.now.addingTimeInterval(elapsed) }
    provider.outcomes.set([.agy: models("gemini-x", effort: "low")])
    func load(_ percent: Int, resetsIn: TimeInterval? = nil) {
      let pool = HarnessFallbackFixtures.pool("gemini", fiveHour: percent, resetsIn: resetsIn)
      usage.outcomes.set([.agy: .loaded(pools: [pool], overage: nil)])
    }
    func refreshOther() throws {
      load(10)
      _ = try report(list(runtime, other))
      XCTAssertNil(store.refreshIfStale(kinds: [.agy]))
    }
    func check(_ expectedCalls: Int, exhausted: Bool, line: UInt = #line) throws {
      let cli = try report(list(runtime, workspace, refresh: false))
      XCTAssertEqual(
        usage.calls.get().filter { $0.command == "a acp" }.count, expectedCalls, line: line)
      XCTAssertEqual(cli["models"]?.arrayValue?.first?["exhausted"], .bool(exhausted), line: line)
    }
    try refreshOther()
    load(100, resetsIn: 60)
    try check(1, exhausted: true)
    elapsed = 59
    try refreshOther()
    try check(1, exhausted: true)
    elapsed = 60
    load(100)
    try check(2, exhausted: true)
    elapsed = 360
    try refreshOther()
    usage.outcomes.set([.agy: .failed])
    try check(3, exhausted: true)
    elapsed = 389
    try refreshOther()
    try check(3, exhausted: true)
    elapsed = 390
    try check(4, exhausted: false)
  }
}

extension HarnessListModelsRuntimeTests {
  func testListUsesLatestEffortsForTheSameModelWhileWaitingForUsage() throws {
    for values: [String]? in [["high"], [], nil] {
      let workspace = UUID()
      let provider = StubHarnessModelProbeProvider()
      let usage = StubHarnessUsageProvider()
      let runtime = makeRuntime(workspaceId: workspace, models: provider, usage: usage)
      let gate = AsyncGate()
      defer {
        gate.release()
        runtime.finalizeForTermination()
      }
      let source = runtime.probeSource(for: .agy, workspaceId: workspace)
      func fetch(_ outcome: HarnessModelProbeOutcome, from target: HarnessProbeSource) {
        provider.outcomes.set([.agy: outcome])
        Support.awaitMainVoid { _ = await runtime.probeModels(from: target, condition: .always) }
      }
      let model = "gemini-x"
      fetch(models(model, effort: "low"), from: source)
      fetch(.failed("取得失敗"), from: source)
      usage.gates.set([gate])
      let request = list(runtime, workspace, refresh: false)
      pumpMain(
        until: { gate.hasEntered && runtime.modelProbeStore.status(for: source) == .idle },
        "一覧の候補確定と使用量取得の開始")
      let updated = values.map { options in
        HarnessEffortCandidates(
          options: options.map { .init(value: $0, detail: nil) }, recommended: nil)
      }
      fetch(
        .fetched(
          choice: .init(
            configId: "model", currentValue: "", options: [.init(value: model, name: model)]),
          origin: .cliModels, efforts: updated.map { [model: $0] } ?? [:]), from: source)
      gate.release()
      let listed = try XCTUnwrap(report(request)["models"]?.arrayValue?.first)
      XCTAssertEqual(listed["id"], .string(model))
      XCTAssertEqual(listed["efforts"], values.map { .array($0.map(HarnessJSONValue.string)) })
    }
  }
}

extension HarnessListModelsRuntimeTests {
  func testInvalidatedListUsesTheCurrentCommandsConfirmedLimitAndEfforts() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("bin")
    try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy")
    ShellPATH.shared = FixedShellPATH(bin.path)
    for previous in ["a acp", nil] {
      try checkChangedCommand(from: previous)
    }
  }

  private func checkChangedCommand(from previous: String?) throws {
    let workspace = UUID()
    let provider = StubHarnessModelProbeProvider()
    let usage = StubHarnessUsageProvider()
    let runtime = makeRuntime(workspaceId: workspace, models: provider, usage: usage)
    let gate = AsyncGate()
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = id == workspace ? previous : "b acp"
      return EffectiveSettings(layer)
    }
    let other = UUID()
    let target = runtime.probeSource(for: .agy, workspaceId: other)
    provider.outcomes.set([.agy: models("gemini-x", effort: "low")])
    usage.outcomes.set([
      .agy: .loaded(
        pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)], overage: nil)
    ])
    Support.awaitMainVoid {
      _ = await runtime.probeModels(from: target, condition: .always)
      await runtime.usageStore.refresh(
        kinds: [.agy], customAdapterCommands: [.agy: "b acp"], workspaceId: other
      ).value
    }
    provider.gates.set([gate])
    provider.outcomes.set([.agy: models("gemini-y", effort: "max")])
    let request = list(runtime, workspace)
    pumpMain(until: { gate.hasEntered })
    let settings = runtime.effectiveSettingsForWorkspace(other)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    runtime.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(workspace, affectsFront: false, commands: .matching(previous)))
    gate.release()
    let cli = try report(request)
    let item = try XCTUnwrap(cli["models"]?.arrayValue?.first)
    XCTAssertEqual(item["id"], .string("gemini-x"))
    XCTAssertEqual(item["efforts"], .array([.string("low")]))
    XCTAssertEqual(item["available"], .bool(false))
    XCTAssertEqual(item["exhausted"], .bool(true))
    XCTAssertEqual(cli["quota"]?["pools"]?.arrayValue?.count, 1)
  }
}
