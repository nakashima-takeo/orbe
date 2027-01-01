import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessListModelsRuntimeTests {
  private typealias Support = HarnessEngineTestSupport

  private func makeRuntime(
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

  private func models(_ model: String, effort: String) -> HarnessModelProbeOutcome {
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
    case conversation
  }

  private struct ModelArrivalCase {
    let refresh: Bool
    let arrival: ModelArrival
    let model: String
    let effort: String?
  }

  private static let arrivalCases: [ModelArrivalCase] = [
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
        fetchModels(from: other)
      }
      let fetches = item.refresh ? 1 : 2
      provider.outcomes.set([.agy: models("gemini-x", effort: "max")])
      usage.gates.set([gate])
      let request = list(runtime, workspace, refresh: item.refresh)
      let store = runtime.modelProbeStore
      pumpMain(until: {
        gate.hasEntered && store.cacheRevision == fetches && store.status(for: .agy) == .idle
      })
      XCTAssertEqual(provider.calls.get().filter { $0.command == "a acp" }.count, fetches)

      provider.outcomes.set([.agy: models("gemini-y", effort: "low")])
      fetchModels(from: item.arrival == .sameCommand ? own : other)
      let registry = runtime.hubRegistry
      XCTAssertEqual(registry.cachedModelChoice(for: .agy)?.options.map(\.value), ["gemini-y"])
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

  func testAgentAndJobUseTheCallersModelSetAndValidateItsSourceBeforeLaunch() throws {
    let workspace = UUID()
    let provider = StubHarnessModelProbeProvider()
    let runtime = makeRuntime(
      workspaceId: workspace, models: provider, usage: StubHarnessUsageProvider())
    defer { runtime.finalizeForTermination() }
    let source = runtime.probeSource(for: .agy, workspaceId: workspace)
    let other = runtime.probeSource(for: .agy, workspaceId: UUID())
    provider.outcomes.set([.agy: models("gemini-x", effort: "low")])
    let response = try Support.awaitMain {
      await runtime.probeModels(from: source, condition: .always)
    }
    provider.outcomes.set([.agy: models("gemini-y", effort: "max")])
    Support.awaitMainVoid { _ = await runtime.probeModels(from: other, condition: .always) }
    let options = HarnessModelCatalog.resolveOptions(for: .agy, hubRegistry: runtime.hubRegistry)
    XCTAssertEqual(options.options.map(\.value), ["gemini-y"])
    let confirmed = response.validated(for: runtime.probeSource(for: .agy, workspaceId: workspace))
    assertLaunches(options: options, result: confirmed, effort: "low")
    assertRefusedEffort(options: options, result: confirmed)
    runtime.effectiveSettingsForWorkspace = { _ in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = "b acp"
      return EffectiveSettings(settings)
    }
    let changed = response.validated(for: runtime.probeSource(for: .agy, workspaceId: workspace))
    XCTAssertEqual(changed, .invalidated)
    let current = HarnessModelCatalogResolvedOptions(
      source: .live,
      choice: .init(
        configId: "model", currentValue: "gemini-x",
        options: [.init(value: "gemini-x", name: "X")]))
    assertLaunches(options: current, result: changed, effort: "max")
    runtime.effectiveSettingsForWorkspace = { _ in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = "a acp"
      return EffectiveSettings(settings)
    }
    runtime.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(workspace, affectsFront: false))
    let invalidated = response.validated(
      for: runtime.probeSource(for: .agy, workspaceId: workspace))
    XCTAssertEqual(invalidated, .invalidated)
    assertLaunches(options: current, result: invalidated, effort: "max")
  }

  func testInvalidatedInitialModelFetchWithoutEffortCannotAuthorizeLaunch() throws {
    let workspace = UUID()
    let provider = StubHarnessModelProbeProvider()
    let runtime = makeRuntime(
      workspaceId: workspace, models: provider, usage: StubHarnessUsageProvider())
    let gate = AsyncGate()
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }
    provider.gates.set([gate])
    provider.outcomes.set([.agy: models("gemini-x", effort: "low")])
    let source = runtime.probeSource(for: .agy, workspaceId: workspace)
    let task = Task { @MainActor in
      await runtime.probeModels(from: source, condition: .modelsMissing)
    }
    pumpMain(until: { gate.hasEntered })
    runtime.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(workspace, affectsFront: false))
    gate.release()
    let response = try Support.awaitMain { await task.value }
    let result = response.validated(for: runtime.probeSource(for: .agy, workspaceId: workspace))
    XCTAssertEqual(result, .invalidated)
    let options = HarnessModelCatalog.resolveOptions(for: .agy, hubRegistry: runtime.hubRegistry)
    XCTAssertEqual(options, .empty)
    let (agent, job) = resolveLaunches(options: options, result: result, effort: nil)
    XCTAssertEqual(agent, .explicitModelOptionsUnavailable(kind: .agy, requested: "gemini-x"))
    XCTAssertEqual(job, .explicitModelOptionsUnavailable(kind: .agy, requested: "gemini-x"))
  }

  private func resolveLaunches(
    options: HarnessModelCatalogResolvedOptions, result: HarnessModelProbeResult, effort: String?
  ) -> (HarnessAgentLaunchResolution, HarnessJobLaunchResolution) {
    let policy = HarnessFallbackFixtures.policy(sources: [
      .agy: .custom(command: "a acp", answersModelProbe: true)
    ])
    let agent = HarnessFallbackResolver.resolveAgentLaunch(
      .init(
        explicitKind: .agy, explicitModel: "gemini-x", explicitEffort: effort, globalChain: [],
        callerKind: .claude, callerModel: nil, lastManualModel: nil, policy: policy),
      modelOptions: { _ in options }, effortCandidates: { _, _ in nil }, probe: result)
    let job = HarnessFallbackResolver.resolveJobLaunch(
      .init(
        explicitKind: .agy, explicitModel: "gemini-x", explicitEffort: effort, globalChain: [],
        fallbackKind: .agy, fallbackModel: nil, lastManualModel: nil, policy: policy),
      modelOptions: { _ in options }, effortCandidates: { _, _ in nil }, probe: result)
    return (agent, job)
  }

  private func assertLaunches(
    options: HarnessModelCatalogResolvedOptions, result: HarnessModelProbeResult, effort: String
  ) {
    let (agent, job) = resolveLaunches(options: options, result: result, effort: effort)
    guard case .launch(let child) = agent, case .launch(let step) = job else {
      return XCTFail("指定モデルの起動拒否 \(agent) \(job)")
    }
    XCTAssertEqual(child.model, "gemini-x")
    XCTAssertEqual(step.model, "gemini-x")
    XCTAssertEqual(child.effort?.effort, effort)
    XCTAssertEqual(step.effort?.effort, effort)
  }

  private func assertRefusedEffort(
    options: HarnessModelCatalogResolvedOptions, result: HarnessModelProbeResult
  ) {
    let (agent, job) = resolveLaunches(options: options, result: result, effort: "max")
    let unavailable = HarnessUnavailableEffort(
      kind: .agy, model: "gemini-x", effort: "max", selectable: ["low"])
    XCTAssertEqual(agent, .explicitEffortUnavailable(unavailable))
    XCTAssertEqual(job, .explicitEffortUnavailable(unavailable))
  }

  func testListDropsInvalidatedEffortsAndQuotaDuringAndAfterModelFetch() throws {
    for (cancel, invalidate) in [(true, true), (false, true), (false, false)] {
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
      if cancel { provider.gates.set([gate]) } else { usage.gates.set([gate]) }
      let request = list(runtime, workspace)
      pumpMain(until: {
        guard gate.hasEntered else { return false }
        if cancel { return runtime.usageStore.quota(for: .agy).state == .loaded }
        return runtime.effortCatalog.candidates(for: .agy, model: model)?.options.first?.value
          == "low"
      })
      if invalidate {
        runtime.invalidateAdapterConfiguration(
          for: .agy, scope: .workspace(workspace, affectsFront: false))
      }
      gate.release()
      let cli = try report(request)
      XCTAssertEqual(gate.wasCancelled, cancel)
      let listed = try XCTUnwrap(cli["models"]?.arrayValue?.first)
      XCTAssertEqual(listed["id"], .string(model))
      XCTAssertEqual(listed["efforts"], invalidate ? nil : .array([.string("low")]))
      XCTAssertEqual(listed["exhausted"], .bool(!invalidate))
      XCTAssertEqual(cli["quota"]?["pools"]?.arrayValue?.count, invalidate ? 0 : 1)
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
