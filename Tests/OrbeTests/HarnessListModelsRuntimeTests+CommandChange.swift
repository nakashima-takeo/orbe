import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessListModelsRuntimeTests {
  private typealias Support = HarnessEngineTestSupport

  private final class Caller {
    let workspace = UUID()
    var command = "a"
  }

  private func makeRuntime(
    _ kind: HarnessAgentKind, caller: Caller, models: StubHarnessModelProbeProvider,
    usage: StubHarnessUsageProvider = StubHarnessUsageProvider()
  ) -> HarnessRuntime {
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { usage }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommand(for: kind)] =
        id == caller.workspace ? caller.command : "a"
      return EffectiveSettings(settings)
    }
    return runtime
  }

  private func choice(_ model: String) -> HarnessModelChoice {
    .init(configId: "model", currentValue: model, options: [.init(value: model, name: model)])
  }

  private func fetched(_ model: String) -> HarnessModelProbeOutcome {
    .fetched(
      choice: choice(model), origin: .acp,
      efforts: [model: .init(options: [.init(value: "low", detail: nil)], recommended: nil)])
  }

  private func list(
    _ kind: HarnessAgentKind, in runtime: HarnessRuntime, _ workspace: UUID
  ) throws -> HarnessJSONValue {
    try report(request(kind, in: runtime, workspace))
  }

  private func request(
    _ kind: HarnessAgentKind, in runtime: HarnessRuntime, _ workspace: UUID
  ) -> Task<String, Error> {
    Task { @MainActor in
      try await runtime.listModels(
        .init(cli: kind, refresh: false), workspaceId: workspace, currentHub: nil)
    }
  }

  private func report(_ request: Task<String, Error>) throws -> HarnessJSONValue {
    let json = try Support.awaitMain { try await request.value }
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    return try XCTUnwrap(root["clis"]?.arrayValue?.first)
  }

  private func usableModels(in runtime: HarnessRuntime, _ workspace: UUID) -> [String] {
    let source = runtime.probeSource(for: .codex, workspaceId: workspace)
    return HarnessModelCatalog.resolveOptions(
      for: .codex, hubRegistry: runtime.hubRegistry, source: source
    ).options.map(\.value)
  }

  func testListDoesNotUseModelsFetchedBeforeTheCommandChanged() throws {
    for kind in [HarnessAgentKind.claude, .codex] {
      for changes in [false, true] {
        let models = StubHarnessModelProbeProvider()
        let caller = Caller()
        let workspace = caller.workspace
        let runtime = makeRuntime(kind, caller: caller, models: models)
        defer { runtime.finalizeForTermination() }
        func setCommand(_ value: String) {
          caller.command = value
          runtime.invalidateAdapterConfiguration(for: kind)
        }
        models.outcomes.set([kind: fetched("x")])
        XCTAssertEqual(try list(kind, in: runtime, workspace)["currentModel"], .string("x"))

        if changes { setCommand("b") }
        models.outcomes.set([kind: .failed("応答がありません。")])
        let cli = try list(kind, in: runtime, workspace)
        XCTAssertEqual(
          cli["models"]?.arrayValue?.map { $0["id"] }, changes ? [] : [.string("x")])
        XCTAssertEqual(cli["currentModel"], changes ? nil : .string("x"))
        XCTAssertEqual(cli["fetchError"], changes ? .string("応答がありません。") : nil)
        XCTAssertEqual(models.calls.get().map(\.command), changes ? ["a", "b"] : ["a"])
        XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: kind), choice("x"))

        runtime.hubRegistry.recordSessionModelChoice(
          choice("y"), from: runtime.probeSource(for: kind, workspaceId: workspace))
        XCTAssertEqual(try list(kind, in: runtime, workspace)["currentModel"], .string("y"))
        setCommand("c")
        XCTAssertNil(try list(kind, in: runtime, workspace)["currentModel"])
      }
    }
  }

  func testWorkspaceDoesNotReuseModelsFetchedBeforeItsCommandWasChangedAndRestored() throws {
    let models = StubHarnessModelProbeProvider()
    let usage = StubHarnessUsageProvider()
    let caller = Caller()
    let workspace = caller.workspace
    let runtime = makeRuntime(.codex, caller: caller, models: models, usage: usage)
    let gate = AsyncGate()
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }
    func changeAndRestoreCommand() {
      for command in ["b", "a"] {
        let previous = caller.command
        caller.command = command
        runtime.invalidateAdapterConfiguration(
          for: .codex,
          scope: .workspace(workspace, affectsFront: false, commands: .matching(previous)))
      }
    }
    usage.gates.set([gate])
    models.outcomes.set([.codex: fetched("x")])
    let pending = request(.codex, in: runtime, workspace)
    pumpMain(until: { gate.hasEntered && self.usableModels(in: runtime, workspace) == ["x"] })
    XCTAssertEqual(usableModels(in: runtime, workspace), ["x"])
    changeAndRestoreCommand()
    gate.release()
    let cli = try report(pending)
    XCTAssertEqual(cli["models"], .array([]))
    XCTAssertEqual(cli["fetchError"], .string(HarnessMessages.modelProbeCancelled))
    XCTAssertEqual(usableModels(in: runtime, workspace), [])
    XCTAssertEqual(usableModels(in: runtime, UUID()), ["x"])

    models.outcomes.set([.codex: fetched("y")])
    XCTAssertEqual(try list(.codex, in: runtime, workspace)["currentModel"], .string("y"))
    XCTAssertEqual(usableModels(in: runtime, workspace), ["y"])

    runtime.hubRegistry.recordSessionModelChoice(
      choice("z"), from: runtime.probeSource(for: .codex, workspaceId: workspace))
    changeAndRestoreCommand()
    XCTAssertEqual(usableModels(in: runtime, workspace), [])
    XCTAssertEqual(usableModels(in: runtime, UUID()), ["z"])
  }

  func testRestoredModelsAndEffortsAreConfirmedOnTheFirstListOfAnotherWorkspace() throws {
    let models = StubHarnessModelProbeProvider()
    let caller = Caller()
    caller.command = "a acp"
    models.outcomes.set([.agy: fetched("x")])
    do {
      let first = makeRuntime(.agy, caller: caller, models: models)
      defer { first.finalizeForTermination() }
      XCTAssertEqual(try list(.agy, in: first, caller.workspace)["currentModel"], .string("x"))
    }
    let other = Caller()
    other.command = "b acp"
    let runtime = makeRuntime(.agy, caller: other, models: models)
    defer { runtime.finalizeForTermination() }
    XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: .agy), choice("x"))
    let source = runtime.probeSource(for: .agy, workspaceId: other.workspace)
    XCTAssertTrue(runtime.effortCatalog.fetchedCandidates(for: source).isEmpty)
    models.outcomes.set([.agy: fetched("y")])
    for _ in 0..<2 {
      let response = try list(.agy, in: runtime, other.workspace)
      XCTAssertEqual(response["models"]?.arrayValue?.map { $0["id"] }, [.string("y")])
    }
    XCTAssertEqual(models.calls.get().map(\.command), ["a acp", "b acp"])
  }

  func testAgentDoesNotUseModelsFetchedBeforeTheCommandChanged() throws {
    let models = StubHarnessModelProbeProvider()
    let caller = Caller()
    let workspace = caller.workspace
    let runtime = makeRuntime(.codex, caller: caller, models: models)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(workspaceId: workspace, kind: .claude))
    }
    Support.prioritize(hub)
    let model = "fake-large"
    for changes in [true, false] {
      models.outcomes.set([.codex: fetched(model)])
      let source = runtime.probeSource(for: .codex, workspaceId: workspace)
      Support.awaitMainVoid { _ = await runtime.probeModels(from: source, condition: .always) }
      models.outcomes.set([.codex: .failed("応答がありません。")])
      models.calls.set([])
      if changes {
        caller.command = "b"
        runtime.invalidateAdapterConfiguration(for: .codex)
      }
      let count = Support.outcomeCount(in: hub)
      hub.submitHuman(
        try Support.toolLine("Agent", ["cli": "codex", "model": model, "prompt": "!say x"]))
      Support.waitForOutcomes(in: hub, atLeast: count + 1)

      XCTAssertEqual(models.calls.get().map(\.command), changes ? ["b"] : [])
      XCTAssertEqual(hub.sessionSnapshot(id: "s2") == nil, changes)
      let rejections = hub.entries(forSession: "s1").compactMap { entry -> String? in
        if case .toolRejected(tool: "Agent", let error, _) = entry { return error }
        return nil
      }
      XCTAssertEqual(
        rejections,
        [
          HarnessMessages.agentExplicitModelOptionsUnavailableError(
            kind: .codex, requested: model, reason: "応答がありません。")
        ])
    }
  }
}

extension HarnessListModelsRuntimeTests {
  func testRestoredAgyCommandUsesItsNewLimitWhileListWaits() throws {
    let workspace = UUID()
    let provider = StubHarnessModelProbeProvider()
    let usage = StubHarnessUsageProvider()
    let runtime = makeRuntime(workspaceId: workspace, models: provider, usage: usage)
    let gate = AsyncGate()
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }
    var command = HarnessAgyConversationCommands().first
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = command
      return EffectiveSettings(layer)
    }
    provider.gates.set([gate])
    usage.outcomes.set([
      .agy: .loaded(
        pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 10, resetsIn: nil)], overage: nil)
    ])
    let pending = request(.agy, in: runtime, workspace)
    let store = runtime.usageStore
    pumpMain(until: { gate.hasEntered && store.canRefreshManually && usage.callCount == 1 })
    for next in [HarnessAgyConversationCommands().second, HarnessAgyConversationCommands().first] {
      let previous = command
      command = next
      runtime.invalidateAdapterConfiguration(
        for: .agy, scope: .workspace(workspace, affectsFront: false, commands: .matching(previous)))
    }
    let source = runtime.probeSource(for: .agy, workspaceId: workspace)
    let adapter = try runtime.adapterResolver.resolveCommand(
      for: .agy, settings: runtime.effectiveSettingsForWorkspace(workspace))
    let model = "gemini-pro"
    runtime.hubRegistry.recordSessionModelChoice(
      .init(configId: "model", currentValue: model, options: [.init(value: model, name: model)]),
      from: source)
    store.handleSignal(
      .quotaExceeded(
        kind: .agy, model: model, sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    gate.release()
    let cli = try report(pending)
    let row = try XCTUnwrap(cli["models"]?.arrayValue?.first)
    XCTAssertEqual(row["available"], .bool(false))
    XCTAssertEqual(row["exhausted"], .bool(true))
    XCTAssertEqual(cli["fetchError"], .string(HarnessMessages.modelProbeCancelled))
  }
}
