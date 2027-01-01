import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessModelCatalogTests: OrbeTestCase {
  func testConcurrentACPResponsesKeepTheCallersModelsAndEffortsTogether() throws {
    let workspace = UUID()
    let models = StubHarnessModelProbeProvider()
    let usage = StubHarnessUsageProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { usage }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let gate = AsyncGate()
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }
    let kinds: [HarnessAgentKind] = [.claude, .codex]
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      for kind in kinds {
        settings[SettingKeys.harnessAdapterCommand(for: kind)] = id == workspace ? "a" : "b"
      }
      settings[SettingKeys.harnessAdapterCommandAgy] = "'"
      return EffectiveSettings(settings)
    }
    func setModels(_ id: String, effort: String) {
      let result = HarnessModelProbeOutcome.fetched(
        choice: .init(configId: "model", currentValue: id, options: [.init(value: id, name: id)]),
        origin: .acp,
        efforts: [id: .init(options: [.init(value: effort, detail: nil)], recommended: nil)])
      models.outcomes.set([.claude: result, .codex: result])
    }
    usage.gates.set([gate])
    setModels("x", effort: "low")
    let request = Task { @MainActor in
      try await runtime.listModels(
        .init(cli: nil, refresh: true), workspaceId: workspace, currentHub: nil)
    }
    pumpMain(until: {
      let catalog = runtime.modelCatalog(
        settings: runtime.effectiveSettingsForWorkspace(workspace), workspaceId: workspace)
      return gate.hasEntered && kinds.allSatisfy { catalog.entry(for: $0).currentModel == "x" }
    })
    setModels("y", effort: "high")
    for kind in kinds {
      let other = runtime.probeSource(for: kind, workspaceId: UUID())
      HarnessEngineTestSupport.awaitMainVoid {
        _ = await runtime.probeModels(from: other, condition: .always)
      }
      XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: kind)?.currentValue, "y")
    }
    gate.release()
    let json = try HarnessEngineTestSupport.awaitMain { try await request.value }
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    let entries = try XCTUnwrap(root["clis"]?.arrayValue)
    for kind in kinds {
      let cli = try XCTUnwrap(entries.first { $0["cli"] == .string(kind.rawValue) })
      XCTAssertEqual(cli["currentModel"], .string("x"))
      XCTAssertEqual(cli["models"]?.arrayValue?.map { $0["id"] }, [.string("x")])
      XCTAssertEqual(cli["models"]?.arrayValue?.first?["efforts"], .array([.string("low")]))
    }
  }

  func testLaunchUsesTheCallersACPModelsWhenAnotherCommandHasUpdatedTheCache() {
    func choice(_ id: String) -> HarnessModelChoice {
      .init(configId: "model", currentValue: id, options: [.init(value: id, name: id)])
    }
    let probe = HarnessModelProbeResult.fetched(
      choice("x"),
      efforts: [
        "x": .init(options: [.init(value: "low", detail: nil)], recommended: nil, isFetched: true)
      ])
    let cache = HarnessModelCatalogResolvedOptions(source: .cached, choice: choice("y"))
    let policy = HarnessFallbackFixtures.policy()
    for kind in [HarnessAgentKind.claude, .codex] {
      let agent = HarnessFallbackResolver.resolveAgentLaunch(
        .init(
          explicitKind: kind, explicitModel: "x", explicitEffort: "low", globalChain: [],
          callerKind: .agy, callerModel: nil, lastManualModel: nil, policy: policy),
        modelOptions: { _ in cache }, effortCandidates: { _, _ in nil }, probe: probe)
      let job = HarnessFallbackResolver.resolveJobLaunch(
        .init(
          explicitKind: kind, explicitModel: "x", explicitEffort: "low", globalChain: [],
          fallbackKind: .agy, fallbackModel: nil, lastManualModel: nil, policy: policy),
        modelOptions: { _ in cache }, effortCandidates: { _, _ in nil }, probe: probe)
      guard case .launch(let child) = agent, case .launch(let step) = job else {
        return XCTFail("指定モデルの起動拒否 \(agent) \(job)")
      }
      let effort = HarnessEffortChoice(kind: kind, model: "x", effort: "low", isRequired: true)
      XCTAssertEqual(child.effort, effort)
      XCTAssertEqual(step.effort, effort)
    }
  }

  func testSanitizeOptionsKeepsOriginalValueAndTruncatesDisplay() {
    let longValid = String(repeating: "a", count: 140)
    let sanitized = HarnessModelCatalog.sanitizeOptions(
      from: HarnessModelChoice(
        configId: "model", currentValue: longValid,
        options: [
          HarnessACPSelectOption(value: longValid, name: String(repeating: "N", count: 150))
        ]
      ))
    XCTAssertEqual(sanitized.count, 1)
    XCTAssertEqual(sanitized[0].value, longValid, "原本モデル ID は切り詰めず保持する")
    XCTAssertEqual(sanitized[0].displayValue.unicodeScalars.count, 120)
    XCTAssertEqual(sanitized[0].displayName.unicodeScalars.count, 120)
  }

  func testSnapshotPathProviderOnceAndOrthogonalAxes() throws {
    XCTAssertEqual(
      HarnessModelCatalogResolvedOptions(source: .live, options: []), .empty,
      "空配列は .none へ正規化される")
    XCTAssertEqual(
      HarnessModelCatalogResolvedOptions(
        source: .none,
        options: [HarnessModelCatalogOption(value: "m1", displayName: "M1", displayValue: "m1")]),
      .empty,
      ".none は空配列へ正規化される")

    let (resolver, callBox) = try makeCountingResolver(executables: ["codex-acp", "agy"])
    let layer = SettingsLayer()
    let claudeOpt = HarnessModelCatalogOption(
      value: "claude-opus-4-6", displayName: "Claude Opus 4.6", displayValue: "claude-opus-4-6")
    let codexOpt = HarnessModelCatalogOption(
      value: "gpt-5.4", displayName: "GPT-5.4", displayValue: "gpt-5.4")

    let snap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(layer),
      adapterResolver: resolver,
      installingKinds: [],
      resolveOptions: { kind in
        switch kind {
        case .claude: HarnessModelCatalogResolvedOptions(source: .cached, options: [claudeOpt])
        case .codex: HarnessModelCatalogResolvedOptions(source: .cached, options: [codexOpt])
        case .agy: .empty
        }
      },
      currentRootKind: nil
    )

    XCTAssertEqual(callBox.count, 1, "3 CLI 全体で pathProvider() は 1 回だけ呼ぶ")
    XCTAssertEqual(snap.entries.map(\.kind), [.claude, .codex, .agy], "claude/codex/agy 固定順")

    let claude = snap.entry(for: .claude)
    XCTAssertFalse(claude.isAdapterAvailable)
    XCTAssertTrue(claude.requiresAdapterSetup)
    XCTAssertFalse(claude.isUncachedAvailable)
    XCTAssertEqual(claude.optionSource, .cached)

    let codex = snap.entry(for: .codex)
    XCTAssertTrue(codex.isAdapterAvailable && !codex.isUncachedAvailable)
    XCTAssertEqual(codex.optionSource, .cached)

    let agy = snap.entry(for: .agy)
    XCTAssertTrue(agy.isAdapterAvailable && agy.isUncachedAvailable)
    XCTAssertEqual(agy.optionSource, .none)

    verifyCurrentRootIsolation(layer: layer, resolver: resolver)
  }

  private func makeCountingResolver(executables: [String]) throws -> (
    HarnessAdapterResolver, PathCounter
  ) {
    let root = TestScratch.caseDir.appendingPathComponent(
      "catalog-snap-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = root.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = root.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    for name in executables {
      _ = try HarnessAdapterTestSupport.makeExecutable(in: pathDir, name: name)
    }
    let callBox = PathCounter()
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adaptersDir },
      pathProvider: {
        callBox.increment()
        return pathDir.path
      })
    return (resolver, callBox)
  }

  private func verifyCurrentRootIsolation(layer: SettingsLayer, resolver: HarnessAdapterResolver) {
    let rootAgySnap = HarnessModelCatalog.snapshot(
      settings: EffectiveSettings(layer),
      adapterResolver: resolver,
      installingKinds: [],
      resolveOptions: { _ in .empty },
      currentRootKind: .agy)
    XCTAssertTrue(rootAgySnap.entry(for: .agy).isCurrentRoot)
    XCTAssertFalse(rootAgySnap.entry(for: .agy).isUncachedAvailable, "現在タブ親は uncached 対象外")
  }

  func testResolveOptionsPrioritizesLiveAndIsolatesCurrentRoot() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { HarnessEngineTestSupport.shutdownAll(registry) }

    let cachedClaude = HarnessModelChoice(
      configId: "model", currentValue: "cached-c",
      options: [HarnessACPSelectOption(value: "cached-c", name: "Cached Claude")])
    let cachedCodex = HarnessModelChoice(
      configId: "model", currentValue: "cached-x",
      options: [HarnessACPSelectOption(value: "cached-x", name: "Cached Codex")])
    registry.commitModelCache(kind: .claude, choice: cachedClaude, origin: .acp)
    registry.commitModelCache(kind: .codex, choice: cachedCodex, origin: .acp)

    let beforeLive = HarnessModelCatalog.resolveOptions(for: .claude, hubRegistry: registry)
    XCTAssertEqual(beforeLive.source, .cached)
    XCTAssertEqual(beforeLive.options.map(\.value), ["cached-c"])

    let hub = try HarnessEngineTestSupport.awaitMain {
      try await registry.openNew(HarnessEngineTestSupport.makeOptions(kind: .claude))
    }
    let live = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: hub)
    XCTAssertEqual(live.source, .live)
    XCTAssertEqual(live.options.map(\.value), ["fake-small", "fake-large"])

    let notReadyHub = try HarnessHub.makeNew(HarnessEngineTestSupport.makeOptions(kind: .claude))
    XCTAssertEqual(notReadyHub.rootSession.process, .none)
    let isolated = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: notReadyHub)
    XCTAssertEqual(isolated, .empty)

    let codexCached = HarnessModelCatalog.resolveOptions(
      for: .codex, hubRegistry: registry, currentHub: hub)
    XCTAssertEqual(codexCached.source, .cached)
    XCTAssertEqual(codexCached.options.map(\.value), ["cached-x"])
  }

  func testResolveAgentOptionsPrefersCallerLiveAndFallsBackToCache() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { HarnessEngineTestSupport.shutdownAll(registry) }

    registry.commitModelCache(
      kind: .claude,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "cached-c",
        options: [HarnessACPSelectOption(value: "cached-c", name: "Cached Claude")]),
      origin: .acp)
    registry.commitModelCache(
      kind: .codex,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "cached-x",
        options: [HarnessACPSelectOption(value: "cached-x", name: "Cached Codex")]),
      origin: .acp)

    let hub = try HarnessEngineTestSupport.awaitMain {
      try await registry.openNew(HarnessEngineTestSupport.makeOptions(kind: .claude))
    }
    let caller = hub.rootSession

    let codex = HarnessModelCatalog.resolveAgentOptions(
      for: .codex, caller: caller, hub: hub, hubRegistry: registry)
    XCTAssertEqual(codex.options.map(\.value), ["cached-x"])

    let claude = HarnessModelCatalog.resolveAgentOptions(
      for: .claude, caller: caller, hub: hub, hubRegistry: registry)
    XCTAssertEqual(claude.options.map(\.value), ["fake-small", "fake-large"])

    let otherCommand = HarnessProbeSource(kind: .claude, customAdapterCommand: "other")
    let otherChoice = HarnessModelChoice(
      configId: "model", currentValue: "other-c",
      options: [HarnessACPSelectOption(value: "other-c", name: "Other Claude")])
    registry.commitModelCache(
      kind: .claude, choice: otherChoice, origin: .acp, source: otherCommand)
    let mismatched = HarnessModelCatalog.resolveAgentOptions(
      for: .claude, caller: caller, hub: hub, hubRegistry: registry, source: otherCommand)
    XCTAssertEqual(mismatched.source, .cached)
    XCTAssertEqual(mismatched.options.map(\.value), ["other-c"])
  }

  func testVerifiedClaudeChoiceRespectsRootIsolationLiveAbsenceAndAgentOptions() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer {
      HarnessEngineTestSupport.shutdownAll(registry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let source = runtime.probeSource(for: .claude, workspaceId: workspace)
    let verified = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [
        HarnessACPSelectOption(value: "default", name: "Default", description: "Opus 4.6"),
        HarnessACPSelectOption(value: "verified-only", name: "Verified Only"),
      ])

    let notReadyClaude = try HarnessHub.makeNew(
      HarnessEngineTestSupport.makeOptions(workspaceId: workspace, kind: .claude))
    notReadyClaude.rootExhaustedStopBanner = HarnessFallbackExhaustedDetail(candidates: [])
    notReadyClaude.recordModelChoice(verified, from: source, isRecoveryVerification: true)
    let isolated = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: notReadyClaude, source: source)
    XCTAssertEqual(isolated, .empty)

    let codexHub = try HarnessEngineTestSupport.awaitMain {
      try await registry.openNew(
        HarnessEngineTestSupport.makeOptions(workspaceId: workspace, kind: .codex))
    }
    codexHub.rootExhaustedStopBanner = HarnessFallbackExhaustedDetail(candidates: [])
    codexHub.recordModelChoice(verified, from: source, isRecoveryVerification: true)
    let withoutLive = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: codexHub, source: source)
    XCTAssertEqual(withoutLive.source, .cached)
    XCTAssertEqual(withoutLive.options.map(\.value), ["default", "verified-only"])

    let otherLiveClaude = try HarnessEngineTestSupport.awaitMain {
      try await registry.openNew(
        HarnessEngineTestSupport.makeOptions(workspaceId: workspace, kind: .claude))
    }
    XCTAssertNotNil(otherLiveClaude.modelChoice())
    let withLive = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: registry, currentHub: codexHub, source: source)
    XCTAssertEqual(withLive.source, .live)
    XCTAssertEqual(withLive.options.map(\.value), ["default", "verified-only"])

    let agentOptions = HarnessModelCatalog.resolveAgentOptions(
      for: .claude, caller: codexHub.rootSession, hub: codexHub, hubRegistry: registry,
      source: source)
    XCTAssertEqual(agentOptions.source, .live)
    XCTAssertEqual(agentOptions.options.map(\.value), ["default", "verified-only"])
  }
}

private final class PathCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func increment() {
    lock.lock()
    value += 1
    lock.unlock()
  }
}
