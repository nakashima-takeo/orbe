import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

private final class UnsettledShellPATH: ShellPATHProviding, @unchecked Sendable {
  let isAwaited = LockedBox(false)
  private let condition = NSCondition()
  private let loginPATH: String
  private let initialPATH: String?
  private var isSettled = false

  init(_ loginPATH: String, initial: String? = nil) {
    self.loginPATH = loginPATH
    initialPATH = initial
  }

  func start() {}

  func value(wait: ShellPATH.Wait) -> String {
    condition.lock()
    defer { condition.unlock() }
    if wait == .settled {
      isAwaited.set(true)
      while !isSettled { condition.wait() }
    }
    return ShellPATH.compose(login: isSettled ? loginPATH : initialPATH)
  }

  func settle() {
    condition.lock()
    defer { condition.unlock() }
    isSettled = true
    condition.broadcast()
  }
}

extension HarnessListModelsRuntimeTests {
  private typealias Support = HarnessEngineTestSupport

  private static let failure = "応答がありません。"

  private func makeRuntime(models: StubHarnessModelProbeProvider) -> HarnessRuntime {
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    return HarnessRuntime.open(for: .absentOrEmpty)
  }

  private func offered(_ model: String, effort: String) -> HarnessModelProbeOutcome {
    .fetched(
      choice: .init(
        configId: "model", currentValue: "", options: [.init(value: model, name: model)]),
      origin: .cliModels,
      efforts: [model: .init(options: [.init(value: effort, detail: nil)], recommended: nil)])
  }

  private func fetchModels(
    in runtime: HarnessRuntime, _ workspace: UUID
  ) -> Task<HarnessModelProbeResult, Never> {
    let source = runtime.probeSource(for: .agy, workspaceId: workspace)
    return Task { @MainActor in
      let response = await runtime.probeModels(from: source, condition: .always)
      return response.validated(for: runtime.probeSource(for: .agy, workspaceId: workspace))
    }
  }

  func testConversationModelsFollowTheExecutableWhenProbingIsUnsupported() throws {
    let runtime = makeRuntime(models: StubHarnessModelProbeProvider())
    defer { runtime.finalizeForTermination() }
    let workspace = UUID()
    let root = TestScratch.caseDir
    let first = try HarnessAdapterTestSupport.makeExecutable(in: root, name: "first")
    let second = try HarnessAdapterTestSupport.makeExecutable(in: root, name: "second")
    let link = root.appendingPathComponent("agy")
    for command in [
      "PATH=$HOME/bin:$PATH \(ShellWord.quoted(link.path)) acp",
      #""$PWD/agy" acp"#, #"PROFILE="$PWD" ./agy acp"#,
      #"PROFILE="$PWD" agy acp"#, #"PROFILE="$PWD" PATH=\#(ShellWord.quoted(root.path)) agy acp"#,
      #"env PROFILE="$PWD" agy acp"#, "HOME=./profile \(ShellWord.quoted(link.path)) acp",
      "env HOME=./profile \(ShellWord.quoted(link.path)) acp",
    ] {
      ShellPATH.shared = FixedShellPATH(
        command.contains(" PATH=") ? "/usr/bin" : "\(root.path):/usr/bin")
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = command
      let settings = EffectiveSettings(layer)
      func models() -> [String] {
        runtime.modelCatalog(settings: settings, workspaceId: workspace, cwd: root.path)
          .entry(for: .agy).options.map(\.value)
      }
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
      let source = runtime.probeSource(for: .agy, workspaceId: workspace, settings: settings)
      runtime.hubRegistry.recordSessionModelChoice(
        .init(configId: "model", currentValue: "x", options: [.init(value: "x", name: "X")]),
        from: source.inDirectory(root.path))
      XCTAssertEqual(models(), ["x"], command)
      try FileManager.default.removeItem(at: link)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
      XCTAssertEqual(models(), [], command)
      try FileManager.default.removeItem(at: link)
    }
  }

  func testListAgentAndJobUseTheModelsOfTheExecutableThePathResolvesTo() throws {
    let models = StubHarnessModelProbeProvider()
    let runtime = makeRuntime(models: models)
    defer { runtime.finalizeForTermination() }
    let workspace = UUID()
    try useAgy(in: "first")
    models.outcomes.set([.agy: offered("gemini-x", effort: "low")])
    let first = try listAgy(in: runtime, workspace)
    XCTAssertEqual(first["models"]?.arrayValue?.map { $0["id"] }, [.string("gemini-x")])
    assertLaunches(true, of: "gemini-x", in: runtime, workspace)

    try useAgy(in: "second")
    models.outcomes.set([.agy: .failed(Self.failure)])
    let failed = try listAgy(in: runtime, workspace)
    XCTAssertEqual(failed["models"], .array([]))
    XCTAssertEqual(failed["fetchError"], .string(Self.failure))

    models.outcomes.set([.agy: offered("gemini-y", effort: "high")])
    let second = try listAgy(in: runtime, workspace)
    XCTAssertEqual(second["models"]?.arrayValue?.map { $0["id"] }, [.string("gemini-y")])
    XCTAssertEqual(
      second["models"]?.arrayValue?.map { $0["efforts"] }, [.array([.string("high")])])
    assertLaunches(true, of: "gemini-y", in: runtime, workspace)
    XCTAssertEqual(models.calls.get().count, 3)
  }

  func testFetchOfThePreviousExecutableIsNeitherSavedNorJoinedAfterThePathChanges() throws {
    for refetches in [false, true] {
      let models = StubHarnessModelProbeProvider()
      let runtime = makeRuntime(models: models)
      let gate = AsyncGate()
      defer {
        gate.release()
        runtime.finalizeForTermination()
      }
      let workspace = UUID()
      try useAgy(in: "first")
      models.gates.set([gate])
      models.outcomes.set([.agy: offered("gemini-x", effort: "low")])
      let earlier = fetchModels(in: runtime, workspace)
      pumpMain(until: { gate.hasEntered })

      try useAgy(in: "second")
      if refetches {
        models.outcomes.set([.agy: offered("gemini-y", effort: "high")])
        let later = fetchModels(in: runtime, workspace)
        let result = try Support.awaitMain { await later.value }
        XCTAssertEqual(result.efforts?["gemini-y"]?.fetchedOptions?.map(\.value), ["high"])
        XCTAssertTrue(gate.wasCancelled)
      }
      gate.release()

      XCTAssertEqual(try Support.awaitMain { await earlier.value }, .invalidated)
      let saved = refetches ? ["gemini-y"] : nil
      XCTAssertEqual(
        runtime.hubRegistry.cachedModelChoice(for: .agy)?.options.map(\.value), saved)
      let source = runtime.probeSource(for: .agy, workspaceId: workspace)
      XCTAssertNil(runtime.effortCatalog.candidates(for: source, model: "gemini-x"))
      XCTAssertEqual(
        runtime.effortCatalog.candidates(for: source, model: "gemini-y")?.options.map(\.value),
        refetches ? ["high"] : nil)
      XCTAssertEqual(runtime.modelProbeStore.status(for: .agy), .idle)
      XCTAssertEqual(models.calls.get().count, refetches ? 2 : 1)
    }
  }

  func testFetchWaitsForTheSettledPathBeforeResolvingTheExecutable() throws {
    for changesConfiguration in [false, true] {
      let bin = TestScratch.caseDir.appendingPathComponent("settled")
      try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy")
      let path = UnsettledShellPATH(bin.path)
      ShellPATH.shared = path
      let models = StubHarnessModelProbeProvider()
      models.outcomes.set([.agy: offered("gemini-x", effort: "low")])
      let runtime = makeRuntime(models: models)
      defer {
        path.settle()
        runtime.finalizeForTermination()
      }
      let workspace = UUID()
      let source = { runtime.probeSource(for: .agy, workspaceId: workspace).agyModels }
      let unsettled = source()
      let requests = [fetchModels(in: runtime, workspace), fetchModels(in: runtime, UUID())]
      pumpMain(until: { path.isAwaited.get() })
      XCTAssertEqual(runtime.modelProbeStore.status(for: .agy), .fetching)
      XCTAssertEqual(source(), unsettled)

      if changesConfiguration {
        runtime.invalidateAdapterConfiguration(for: .agy)
      } else {
        path.settle()
      }
      for request in requests {
        let result = try Support.awaitMain { await request.value }
        XCTAssertEqual(result == .invalidated, changesConfiguration)
        XCTAssertEqual(
          result.efforts?["gemini-x"]?.fetchedOptions?.map(\.value),
          changesConfiguration ? nil : ["low"])
      }
      pumpMain(until: { !runtime.modelProbeStore.hasActiveProbes })
      XCTAssertEqual(runtime.modelProbeStore.status(for: .agy), .idle)
      XCTAssertEqual(source() == unsettled, changesConfiguration)
      XCTAssertEqual(models.calls.get().count, changesConfiguration ? 0 : 1)
      if !changesConfiguration {
        assertLaunches(true, of: "gemini-x", in: runtime, workspace)
      }
    }
  }

  func testDefaultEffortUsesItsSettledCommandOnlyWhileConfigurationMatches() throws {
    for changes in [false, true] {
      let bin = TestScratch.caseDir.appendingPathComponent("settled")
      try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy")
      let path = UnsettledShellPATH(bin.path)
      ShellPATH.shared = path
      let models = StubHarnessModelProbeProvider()
      let runtime = makeRuntime(models: models)
      defer {
        path.settle()
        runtime.finalizeForTermination()
      }
      let workspace = UUID()
      let model = "gemini-x"
      models.outcomes.set([.agy: offered(model, effort: "low")])
      var command: String?
      let source = HarnessDefaultEffortSource(
        configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
        folder: { TestScratch.caseDir.path },
        probeSource: {
          runtime.probeSource(for: $0, workspaceId: workspace, customAdapterCommand: command)
        })
      let editor = HarnessDefaultEffortEditor(
        kind: .agy, model: model, source: source, localization: LocalizationStore(language: .ja))
      pumpMain(until: { path.isAwaited.get() }, "ログインシェルの検索パスの確定待ち")
      if changes { command = "other acp" }
      path.settle()
      pumpMain(until: { !models.calls.get().isEmpty && !runtime.modelProbeStore.hasActiveProbes })
      if changes {
        nextTurn()
      } else {
        pumpMain(until: { editor.content.rows.compactMap(\.value) == ["low"] }, "既定値の選択肢の反映")
      }
      XCTAssertEqual(editor.content.rows.compactMap(\.value), changes ? [] : ["low"])
    }
  }

  func testReportedEffortUpdatesOnlyTheExecutableConnectedWhilePATHSettles() throws {
    let connected = TestScratch.caseDir.appendingPathComponent("connected")
    let settled = TestScratch.caseDir.appendingPathComponent("settled")
    let model = "fake-small"
    let script = """
      #!/bin/sh
      exec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy --efforts-json '{"fake-small":{"values":["high"]}}'
      """
    try HarnessAdapterTestSupport.makeExecutable(in: connected, name: "agy", body: script)
    try HarnessAdapterTestSupport.makeExecutable(in: settled, name: "agy")
    for changes in [true, false] {
      let login = changes ? settled : connected
      let path = UnsettledShellPATH("\(login.path):/other", initial: connected.path)
      ShellPATH.shared = path
      let models = StubHarnessModelProbeProvider()
      models.outcomes.set([.agy: offered(model, effort: "low")])
      let runtime = makeRuntime(models: models)
      defer {
        path.settle()
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let workspace = UUID()
      let request = fetchModels(in: runtime, workspace)
      pumpMain(until: { path.isAwaited.get() })
      let launcher = runtime.makeAdapterLauncher {
        runtime.effectiveSettingsForWorkspace(workspace)
      }
      let hub = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(workspaceId: workspace, kind: .agy, model: model, launcher: launcher))
      }
      path.settle()
      let fetched = try Support.awaitMain { await request.value }
      XCTAssertEqual(fetched.efforts?[model]?.fetchedOptions?.map(\.value), ["low"])
      hub.submitHuman("!effort-update high")
      Support.waitForOutcomes(in: hub, atLeast: 1)

      let cli = try listAgy(in: runtime, workspace)
      let option = try XCTUnwrap(cli["models"]?.arrayValue?.first { $0["id"] == .string(model) })
      XCTAssertEqual(option["efforts"], .array([.string("low")]))
      let settledSource = runtime.probeSource(for: .agy, workspaceId: workspace)
      XCTAssertEqual(
        runtime.effortCatalog.candidates(for: settledSource, model: model)?.options.map(\.value),
        changes ? ["low"] : ["high"])
      let connectedSource = try XCTUnwrap(hub.rootSession.connection?.probeSource)
      XCTAssertEqual(
        runtime.effortCatalog.candidates(for: connectedSource, model: model)?.options.map(\.value),
        ["high"])
      XCTAssertEqual(models.calls.get().count, 1)
    }
  }

  func testOtherConversationModelsDoNotReplaceTheListOrRejectTheCallersAgent() throws {
    for closed in [false, true] {
      for launchesAgent in [false, true] {
        let provider = StubHarnessModelProbeProvider()
        let runtime = makeRuntime(models: provider)
        defer {
          Support.shutdownAll(runtime.hubRegistry)
          runtime.finalizeForTermination()
        }
        let first = UUID()
        let second = UUID()
        let commands = HarnessAgyConversationCommands()
        runtime.effectiveSettingsForWorkspace = { commands.settings(first: $0 == first) }
        let other = try commands.open(in: runtime, workspace: first)
        if closed { Support.shutdownAll(runtime.hubRegistry) }
        let settings = runtime.effectiveSettingsForWorkspace(first)
        XCTAssertEqual(
          runtime.modelCatalog(settings: settings, workspaceId: first).entry(for: .agy)
            .currentModel,
          "fake-small")
        let callerSettings = runtime.effectiveSettingsForWorkspace(second)
        let catalog = runtime.modelCatalog(settings: callerSettings, workspaceId: second)
        XCTAssertEqual(catalog.entry(for: .agy).optionSource, .none)
        provider.outcomes.set([.agy: offered("gemini-y", effort: "high")])
        if launchesAgent {
          let caller = try commands.open(in: runtime, workspace: second, kind: .claude)
          caller.submitHuman(
            try Support.toolLine(
              "Agent", ["cli": "agy", "model": "gemini-y", "prompt": "!say y"]))
          Support.waitForOutcomes(in: caller, atLeast: 1)
          Support.waitForOutcomes(in: caller, sessionId: "s2", atLeast: 1)
          XCTAssertEqual(caller.sessionSnapshot(id: "s2")?.model, "gemini-y")
        } else {
          let cli = try listAgy(in: runtime, second)
          XCTAssertEqual(cli["models"]?.arrayValue?.map { $0["id"] }, [.string("gemini-y")])
          assertLaunches(true, of: "gemini-y", in: runtime, second)
          if !closed {
            let live = runtime.modelCatalog(
              settings: callerSettings, workspaceId: second, currentHub: other)
            XCTAssertEqual(live.entry(for: .agy).currentModel, "fake-small")
          }
        }
        XCTAssertEqual(provider.calls.get().map(\.command), [commands.second])
      }
    }
  }

  func testConversationModelListsOnlyTheEffortsOfTheCallersCommand() throws {
    let model = Self.agyModel
    for succeeds in [true, false] {
      let models = StubHarnessModelProbeProvider()
      let runtime = makeRuntime(models: models)
      defer { runtime.finalizeForTermination() }
      let caller = UUID()
      runtime.effectiveSettingsForWorkspace = { id in
        var settings = SettingsLayer()
        settings[SettingKeys.harnessAdapterCommandAgy] = id == caller ? "a acp" : "b acp"
        return EffectiveSettings(settings)
      }
      runtime.hubRegistry.recordSessionModelChoice(
        .init(configId: "model", currentValue: model, options: [.init(value: model, name: model)]),
        from: runtime.probeSource(for: .agy, workspaceId: caller))
      models.outcomes.set([.agy: offered(model, effort: "low")])
      let other = fetchModels(in: runtime, UUID())
      Support.awaitMainVoid { _ = await other.value }

      models.outcomes.set([
        .agy: succeeds ? offered(model, effort: "high") : .failed(Self.failure)
      ])
      let cli = try listAgy(in: runtime, caller)

      let listed = try XCTUnwrap(cli["models"]?.arrayValue?.first)
      XCTAssertEqual(listed["id"], .string(model))
      XCTAssertEqual(listed["efforts"], succeeds ? .array([.string("high")]) : nil)
      XCTAssertEqual(cli["fetchError"], succeeds ? nil : .string(Self.failure))
      XCTAssertEqual(models.calls.get().map(\.command), ["b acp", "a acp"])
    }
  }
}
