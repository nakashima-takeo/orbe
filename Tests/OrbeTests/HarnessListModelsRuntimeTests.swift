import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessListModelsRuntimeTests: OrbeTestCase {
  private let workspace = UUID()

  func testListModelsFetchesWithCallerWorkspaceSettingsAndMarksExhaustedModels() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    runtime.effectiveSettingsForWorkspace = { [workspace] id in
      var layer = SettingsLayer()
      if id == workspace { layer[SettingKeys.harnessAdapterCommand(for: .codex)] = command }
      return EffectiveSettings(layer)
    }
    provider.outcomes.set([
      .codex: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "gpt-5.4",
          options: [
            HarnessACPSelectOption(value: "gpt-5.4", name: "GPT-5.4"),
            HarnessACPSelectOption(value: "gpt-5.2", name: "GPT-5.2"),
          ]),
        origin: .acp)
    ])
    let quota = try XCTUnwrap(
      HarnessJSONValue.parse(
        line: Data(
          (#"{"pools":[{"poolId":"codex","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":30,"window":"PT5H"}]},"#
            + #"{"poolId":"gpt-5.4","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#).utf8)))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .codex, status: try XCTUnwrap(HarnessACPDecode.quotaStatus(quota))))

    let json = try HarnessEngineTestSupport.awaitMain {
      try await runtime.listModels(
        HarnessListModelsInput(cli: .codex, refresh: false), workspaceId: self.workspace,
        currentHub: nil)
    }

    XCTAssertEqual(provider.calls.get().map(\.command), [command])
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    let codex = try XCTUnwrap(root["clis"]?.arrayValue?.first)
    XCTAssertEqual(codex["cli"], .string("codex"))
    XCTAssertEqual(codex["available"], .bool(true))
    XCTAssertEqual(codex["currentModel"], .string("gpt-5.4"))
    let models = try XCTUnwrap(codex["models"]?.arrayValue)
    XCTAssertEqual(models.map { $0["id"] }, [.string("gpt-5.4"), .string("gpt-5.2")])
    XCTAssertEqual(
      models.map { $0["poolIds"] }, [.array([.string("gpt-5.4")]), .array([.string("codex")])])
    XCTAssertEqual(models.map { $0["exhausted"] }, [.bool(true), .bool(false)])
    XCTAssertEqual(codex["quota"]?["state"], .string("loaded"))
  }

  func testListModelsReportsReservationThresholdAndAvailabilityPerModel() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommand(for: .codex)] = command
      layer[SettingKeys.harnessFallbackThreshold] = .percent90
      return EffectiveSettings(layer)
    }
    provider.outcomes.set([
      .codex: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "gpt-5.4",
          options: [
            HarnessACPSelectOption(value: "gpt-5.4", name: "GPT-5.4"),
            HarnessACPSelectOption(value: "gpt-5.2", name: "GPT-5.2"),
          ]),
        origin: .acp)
    ])
    let quota = try XCTUnwrap(
      HarnessJSONValue.parse(
        line: Data(
          (#"{"pools":[{"poolId":"codex","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":92,"window":"PT5H"}]},"#
            + #"{"poolId":"gpt-5.4","state":"available","meters":["#
            + #"{"meterId":"primary","usedPercent":10,"window":"PT5H"}]}]}"#).utf8)))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .codex, status: try XCTUnwrap(HarnessACPDecode.quotaStatus(quota))))
    try runtime.configStore.setPoolReserved(true, kind: .codex, poolId: "gpt-5.4")

    let json = try HarnessEngineTestSupport.awaitMain {
      try await runtime.listModels(
        HarnessListModelsInput(cli: .codex, refresh: false), workspaceId: self.workspace,
        currentHub: nil)
    }

    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    XCTAssertEqual(root["policy"]?["thresholdPercent"], .int(90))
    XCTAssertEqual(root["policy"]?["overage"], .string("never"))
    let codex = try XCTUnwrap(root["clis"]?.arrayValue?.first)
    let models = try XCTUnwrap(codex["models"]?.arrayValue)
    XCTAssertEqual(models.map { $0["id"] }, [.string("gpt-5.4"), .string("gpt-5.2")])
    XCTAssertEqual(models.map { $0["reserved"] }, [.bool(true), .bool(false)])
    XCTAssertEqual(models.map { $0["thresholdReached"] }, [.bool(false), .bool(true)])
    XCTAssertEqual(models.map { $0["exhausted"] }, [.bool(false), .bool(false)])
    XCTAssertEqual(models.map { $0["available"] }, [.bool(false), .bool(false)])
    XCTAssertEqual(codex["quota"]?["reservedPoolIds"], .array([.string("gpt-5.4")]))
    let pools = try XCTUnwrap(codex["quota"]?["pools"]?.arrayValue)
    XCTAssertEqual(pools.map { $0["reserved"] }, [.bool(false), .bool(true)])
    XCTAssertEqual(pools.map { $0["thresholdReached"] }, [.bool(true), .bool(false)])
  }

  func testListModelsReturnsTheEffortsOfEachModelOfTheCallingConversation() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = "'\(HarnessTestSupport.fakeACPPath)'"
      return EffectiveSettings(layer)
    }
    let hub = try HarnessEngineTestSupport.awaitMain {
      let settings = runtime.effectiveSettingsForWorkspace(self.workspace)
      return try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: self.workspace, kind: .claude,
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    let (small, large) = (HarnessEffortTestCase.small, HarnessEffortTestCase.large)
    func setCLIEfforts(_ efforts: [String: [String]]) {
      provider.outcomes.set([
        .claude: .fetched(
          choice: HarnessModelChoice(
            configId: "model", currentValue: small,
            options: [.init(value: small, name: small), .init(value: large, name: large)]),
          origin: .acp,
          efforts: efforts.mapValues { values in
            HarnessEffortCandidates(
              options: values.map { HarnessEffortOption(value: $0, detail: nil) },
              recommended: nil)
          })
      ])
    }
    func listedEfforts(refresh: Bool = false) throws -> [String: [HarnessJSONValue]] {
      let json = try HarnessEngineTestSupport.awaitMain {
        try await runtime.listModels(
          HarnessListModelsInput(cli: .claude, refresh: refresh), workspaceId: self.workspace,
          currentHub: hub)
      }
      let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
      let models = try XCTUnwrap(root["clis"]?.arrayValue?.first?["models"]?.arrayValue)
      XCTAssertEqual(models.map { $0["id"] }, [.string(small), .string(large)])
      return models.reduce(into: [:]) { efforts, model in
        guard let id = model["id"]?.stringValue else { return }
        efforts[id] = model["efforts"]?.arrayValue
      }
    }

    setCLIEfforts([small: ["low", "high"]])
    XCTAssertEqual(try listedEfforts(), [small: [.string("low"), .string("high")]])
    setCLIEfforts([small: ["low", "max"], large: []])
    XCTAssertEqual(
      try listedEfforts(), [small: [.string("low"), .string("high")]], "取得済みなら取り直さない")
    XCTAssertEqual(
      try listedEfforts(refresh: true), [small: [.string("low"), .string("max")], large: []])

    setCLIEfforts([small: ["ultra"]])
    runtime.invalidateAdapterConfiguration(for: .claude)
    XCTAssertEqual(try listedEfforts(), [small: [.string("ultra")]])
  }

  func testFallbackPolicyChangesAreDeliveredThroughSingleSignal() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    var reasons: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { reasons.append($0) }
    let start = runtime.policySignals.revision

    try runtime.configStore.recordManualSelection(kind: .codex, model: "gpt-5.4")
    XCTAssertEqual(runtime.policySignals.revision, start, "手動選択の記録は判定材料ではない")
    XCTAssertEqual(reasons, [])

    let quota = try XCTUnwrap(
      HarnessJSONValue.parse(
        line: Data(#"{"pools":[{"poolId":"codex","state":"available","meters":[]}]}"#.utf8)))
    let changes: [(HarnessFallbackPolicyChangeReason, () throws -> Void)] = [
      (
        .config(.fallbackPriorities),
        {
          try runtime.configStore.setGlobalFallbackPriority(
            [HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")])
        }
      ),
      (
        .config(.reservedPools),
        { try runtime.configStore.setPoolReserved(true, kind: .codex, poolId: "codex") }
      ),
      (
        .usage(.codex),
        {
          runtime.usageStore.handleSignal(
            .quotaStatusUpdated(
              kind: .codex, status: try XCTUnwrap(HarnessACPDecode.quotaStatus(quota))))
        }
      ),
      (.settings, { runtime.notifyFallbackSettingsChanged() }),
    ]
    for (expected, change) in changes {
      let before = reasons.count
      try change()
      XCTAssertTrue(reasons.dropFirst(before).contains(expected), "\(expected) が集約口から届く")
    }
    XCTAssertEqual(runtime.policySignals.revision, start + UInt64(reasons.count))
  }

  func testForcedAgyUsageIsReturnedToItsCallerAfterAnotherWorkspaceUpdatesTheDisplay() throws {
    let models = StubHarnessModelProbeProvider()
    let usage = StubHarnessUsageProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { usage }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let first = AsyncGate()
    let second = AsyncGate()
    let modelGate = AsyncGate()
    defer {
      first.release()
      second.release()
      modelGate.release()
      runtime.finalizeForTermination()
    }
    runtime.setCustomAdapterCommandProvider { $0 == .agy ? "b acp" : nil }
    runtime.effectiveSettingsForWorkspace = { [workspace] id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = id == workspace ? "a acp" : "b acp"
      return EffectiveSettings(settings)
    }
    let model = "gemini-3-pro"
    models.outcomes.set([
      .agy: .fetched(
        choice: HarnessModelChoice(
          configId: "model", currentValue: "", options: [.init(value: model, name: model)]),
        origin: .cliModels)
    ])
    models.gates.set([modelGate])
    usage.gates.set([first, second])
    let input = HarnessListModelsInput(cli: .agy, refresh: true)
    let request = Task { @MainActor in
      try await runtime.listModels(input, workspaceId: self.workspace, currentHub: nil)
    }
    pumpMain(until: { first.hasEntered && modelGate.hasEntered })
    let joined = runtime.usageStore.refresh(kinds: [.agy], customAdapterCommands: [.agy: "a acp"])
    let recovery = runtime.recoveryServices(workspaceId: UUID())
    let other = Task { @MainActor in await recovery.refreshUsage([.agy]) }
    pumpMain(until: { second.hasEntered })
    XCTAssertEqual(usage.calls.get().map(\.command), ["a acp", "b acp"])
    let exhausted = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
    usage.outcomes.set([.agy: .loaded(pools: [exhausted], overage: nil)])
    first.release()
    HarnessEngineTestSupport.awaitMainVoid { await joined.value }
    XCTAssertEqual(
      runtime.usageStore.launchQuotas(agyCommand: "a acp")[.agy]?.pools, [exhausted])
    let available = HarnessFallbackFixtures.pool("gemini", fiveHour: 5, resetsIn: nil)
    usage.outcomes.set([.agy: .loaded(pools: [available], overage: nil)])
    second.release()
    HarnessEngineTestSupport.awaitMainVoid { await other.value }
    XCTAssertEqual(runtime.usageStore.launchQuotas(agyCommand: "b acp")[.agy]?.pools, [available])
    XCTAssertEqual(runtime.usageStore.quota(for: .agy).pools, [available])
    modelGate.release()
    let json = try HarnessEngineTestSupport.awaitMain { try await request.value }
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    let agy = try XCTUnwrap(root["clis"]?.arrayValue?.first)
    XCTAssertEqual(agy["models"]?.arrayValue?.first?["exhausted"], .bool(true))
    XCTAssertEqual(usage.callCount, 2)
  }

  func testListModelsFetchesModelsAndQuotaOnlyForAvailableCLIsWithCallerCommand() throws {
    let modelProvider = StubHarnessModelProbeProvider()
    let usageProvider = StubHarnessUsageProvider()
    HarnessModelProbeProviderFactory.makeOverride = { modelProvider }
    HarnessUsageProviderFactory.makeOverride = { usageProvider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    runtime.setCustomAdapterCommandProvider { _ in "front-adapter" }
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    runtime.effectiveSettingsForWorkspace = { [workspace] id in
      var layer = SettingsLayer()
      if id == workspace {
        layer[SettingKeys.harnessAdapterCommand(for: .codex)] = command
        layer[SettingKeys.harnessAdapterCommand(for: .claude)] = "unclosed 'quote"
        layer[SettingKeys.harnessAdapterCommand(for: .agy)] = "unclosed 'quote"
      }
      return EffectiveSettings(layer)
    }
    usageProvider.outcomes.set([.codex: .loaded(pools: [], overage: nil)])

    for refresh in [false, true] {
      _ = try HarnessEngineTestSupport.awaitMain {
        try await runtime.listModels(
          HarnessListModelsInput(cli: nil, refresh: refresh), workspaceId: self.workspace,
          currentHub: nil)
      }
    }

    XCTAssertEqual(modelProvider.calls.get().map(\.kind), [.codex, .codex])
    XCTAssertEqual(modelProvider.calls.get().map(\.command), [command, command])
    XCTAssertEqual(usageProvider.calls.get().map(\.kind), [.codex, .codex])
    XCTAssertEqual(usageProvider.calls.get().map(\.command), [command, command])
  }
}
