import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessListModelsRuntimeTests {
  private typealias Support = HarnessEngineTestSupport

  static let agyModel = "gemini-x"

  func listAgy(
    in runtime: HarnessRuntime, _ workspace: UUID, refresh: Bool = false
  ) throws -> HarnessJSONValue {
    let json = try Support.awaitMain {
      try await runtime.listModels(
        .init(cli: .agy, refresh: refresh), workspaceId: workspace, currentHub: nil)
    }
    return try agyReport(json)
  }

  private func agyReport(_ json: String) throws -> HarnessJSONValue {
    let root = try XCTUnwrap(HarnessJSONValue.parse(line: Data(json.utf8)))
    return try XCTUnwrap(root["clis"]?.arrayValue?.first)
  }

  private func resolveLaunches(
    of model: String, in runtime: HarnessRuntime, _ workspace: UUID
  ) -> (HarnessAgentLaunchResolution, HarnessJobLaunchResolution) {
    let options = HarnessModelCatalog.resolveOptions(
      for: .agy, hubRegistry: runtime.hubRegistry,
      source: runtime.probeSource(for: .agy, workspaceId: workspace))
    let agent = HarnessFallbackResolver.resolveAgentLaunch(
      .init(
        explicitKind: .agy, explicitModel: model, explicitEffort: nil, globalChain: [],
        callerKind: .claude, callerModel: nil, lastManualModel: nil,
        policy: runtime.fallbackLaunchContext(workspaceId: workspace).policy),
      modelOptions: { _ in options }, effortCandidates: { _, _ in nil }, probe: nil)
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    let inspection = HarnessWorkspaceInspection.make(
      settings: settings, runtime: runtime,
      adapterStatuses: runtime.inspectAdapters(settings: settings))
    let job = HarnessFallbackResolver.resolveJobLaunch(
      .init(
        explicitKind: .agy, explicitModel: model, explicitEffort: nil, globalChain: [],
        fallbackKind: .agy, fallbackModel: nil, lastManualModel: nil, policy: inspection.policy),
      modelOptions: { _ in options }, effortCandidates: { _, _ in nil }, probe: nil)
    return (agent, job)
  }

  func assertLaunches(
    _ expected: Bool, of model: String? = nil, in runtime: HarnessRuntime, _ workspace: UUID,
    line: UInt = #line
  ) {
    let (agent, job) = resolveLaunches(of: model ?? Self.agyModel, in: runtime, workspace)
    switch (agent, job) {
    case (.launch, .launch): XCTAssertTrue(expected, line: line)
    case (.allFallbackCandidatesUnavailable, .explicitTargetUnavailable):
      XCTAssertFalse(expected, line: line)
    default: XCTFail("一覧と異なる起動判定 \(agent) \(job)", line: line)
    }
  }

  private func makeRuntime(usage: StubHarnessUsageProvider) -> HarnessRuntime {
    let models = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { models }
    HarnessUsageProviderFactory.makeOverride = { usage }
    models.outcomes.set([
      .agy: .fetched(
        choice: .init(
          configId: "model", currentValue: "",
          options: [.init(value: Self.agyModel, name: Self.agyModel)]),
        origin: .cliModels,
        efforts: [
          Self.agyModel: .init(options: [.init(value: "low", detail: nil)], recommended: nil)
        ])
    ])
    return HarnessRuntime.open(for: .absentOrEmpty)
  }

  private func load(_ percent: Int, into usage: StubHarnessUsageProvider) {
    let pool = HarnessFallbackFixtures.pool("gemini", fiveHour: percent, resetsIn: nil)
    usage.outcomes.set([.agy: .loaded(pools: [pool], overage: nil)])
  }

  func testListAgentAndJobUseTheAgyQuotaOfTheirOwnWorkspace() throws {
    let usage = StubHarnessUsageProvider()
    let runtime = makeRuntime(usage: usage)
    defer { runtime.finalizeForTermination() }
    let (available, exhausted, uninstalled) = (UUID(), UUID(), UUID())
    let commands = [available: "a acp", exhausted: "b acp"]
    runtime.setCustomAdapterCommandProvider { $0 == .agy ? "b acp" : nil }
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = commands[id] ?? "'"
      return EffectiveSettings(settings)
    }
    for (workspace, percent) in [(available, 10), (exhausted, 100)] {
      load(percent, into: usage)
      _ = try listAgy(in: runtime, workspace, refresh: true)
    }
    XCTAssertEqual(runtime.usageStore.quota(for: .agy).pools.first?.fiveHour?.usedPercent, 100)

    for workspace in [available, exhausted] {
      let launches = workspace == available
      let model = try XCTUnwrap(listAgy(in: runtime, workspace)["models"]?.arrayValue?.first)
      XCTAssertEqual(model["available"], .bool(launches))
      XCTAssertEqual(model["exhausted"], .bool(!launches))
      assertLaunches(launches, in: runtime, workspace)
    }
    XCTAssertEqual(usage.calls.get().map(\.command), ["a acp", "b acp"])

    let cli = try listAgy(in: runtime, uninstalled)
    XCTAssertEqual(cli["available"], .bool(false))
    XCTAssertEqual(cli["quota"]?["state"], .string("idle"))
    XCTAssertEqual(cli["quota"]?["pools"], .array([]))
    let policy = runtime.fallbackLaunchContext(workspaceId: uninstalled).policy
    XCTAssertNil(policy.quotasByKind[.agy])
  }

  func useAgy(in folder: String) throws {
    let bin = TestScratch.caseDir.appendingPathComponent(folder)
    try HarnessAdapterTestSupport.makeExecutable(in: bin, name: "agy")
    ShellPATH.shared = FixedShellPATH("\(bin.path):/usr/bin:/bin")
  }

  func testAgyQuotaIsUsedOnlyWhileThePathResolvesToTheSameExecutable() throws {
    for changes in [false, true] {
      let usage = StubHarnessUsageProvider()
      let runtime = makeRuntime(usage: usage)
      defer { runtime.finalizeForTermination() }
      let workspace = UUID()
      try useAgy(in: "first")
      load(100, into: usage)
      _ = try listAgy(in: runtime, workspace, refresh: true)
      if changes {
        try useAgy(in: "second")
        let source = runtime.probeSource(for: .agy, workspaceId: workspace)
        Support.awaitMainVoid {
          _ = await runtime.probeModels(from: source, condition: .modelsMissing)
        }
      }
      assertLaunches(changes, in: runtime, workspace)

      load(10, into: usage)
      let model = try XCTUnwrap(listAgy(in: runtime, workspace)["models"]?.arrayValue?.first)
      XCTAssertEqual(model["exhausted"], .bool(!changes))
      XCTAssertEqual(usage.callCount, changes ? 2 : 1)
      assertLaunches(changes, in: runtime, workspace)
    }
  }

  func testListJoinsTheRunningAgyRefreshOfTheSameExecutable() throws {
    try checkListDuringAgyRefresh(changesExecutable: false)
  }

  func testListRunsIndependentlyOfAConnectedAgyManualRefreshForAnotherExecutable() throws {
    try checkListDuringAgyRefresh(changesExecutable: true)
  }

  private func checkListDuringAgyRefresh(changesExecutable: Bool) throws {
    let usage = StubHarnessUsageProvider(resumeOnCancel: false)
    let runtime = makeRuntime(usage: usage)
    let gate = AsyncGate()
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    try useAgy(in: "first")
    load(10, into: usage)
    usage.gates.set([gate])
    let adapter = try runtime.adapterResolver.resolveCommand(
      for: .agy, settings: runtime.effectiveSettingsForWorkspace(workspace))
    let selection = HarnessUsageSelection(connected: adapter)
    let earlier = runtime.usageStore.refresh(kinds: [.agy], isManual: true, connectedAgy: adapter)
    pumpMain(until: { gate.hasEntered })
    if changesExecutable { try useAgy(in: "second") }
    let request = Task { @MainActor in
      try await runtime.listModels(
        .init(cli: .agy, refresh: true), workspaceId: workspace, currentHub: nil)
    }
    pumpMain(until: {
      runtime.modelCatalog(
        settings: runtime.effectiveSettingsForWorkspace(workspace), workspaceId: workspace
      )
      .entry(for: .agy).options.map(\.value) == [Self.agyModel]
    })
    XCTAssertFalse(gate.wasCancelled)
    func assertQuota() throws {
      let json = try Support.awaitMain { try await request.value }
      let quota = try XCTUnwrap(agyReport(json)["quota"])
      XCTAssertEqual(quota["state"], .string("loaded"))
      XCTAssertEqual(quota["pools"]?.arrayValue?.first?["fiveHour"]?["usedPercent"], .int(10))
    }
    if changesExecutable {
      try assertQuota()
      load(100, into: usage)
    }
    gate.release()
    Support.awaitMainVoid { await earlier.value }
    XCTAssertEqual(
      selection.quotas(in: runtime.usageStore)[.agy]?.pools.first?.fiveHour?.usedPercent,
      changesExecutable ? 100 : 10)
    if !changesExecutable { try assertQuota() }
    let model = try XCTUnwrap(listAgy(in: runtime, workspace)["models"]?.arrayValue?.first)
    XCTAssertEqual(model["exhausted"], .bool(false))
    XCTAssertEqual(usage.callCount, changesExecutable ? 2 : 1)
  }

  func testBackgroundListKeepsItsUsageRefreshWhenTheFrontCommandChanges() throws {
    for command in ["a acp", "b acp", "c acp"] {
      try checkBackgroundRefresh(command)
    }
  }

  private func checkBackgroundRefresh(_ command: String) throws {
    let usage = StubHarnessUsageProvider()
    let runtime = makeRuntime(usage: usage)
    let gate = AsyncGate()
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }
    let front = UUID()
    let background = UUID()
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = id == front ? "c acp" : command
      return EffectiveSettings(settings)
    }
    runtime.setCustomAdapterCommandProvider { _ in "c acp" }
    usage.gates.set([gate])
    let request = Task { @MainActor in
      try await runtime.listModels(
        .init(cli: .agy, refresh: true), workspaceId: background, currentHub: nil)
    }
    pumpMain(until: {
      gate.hasEntered
        && runtime.modelCatalog(
          settings: runtime.effectiveSettingsForWorkspace(background), workspaceId: background
        ).entry(for: .agy).options.map(\.value) == [Self.agyModel]
    })
    let shared =
      command == "a acp"
      ? runtime.usageStore.refresh(
        kinds: [.agy], customAdapterCommands: [.agy: "a acp"]) : nil
    load(20, into: usage)
    runtime.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(front, affectsFront: true, commands: .matching("a acp")))
    let refresh = runtime.usageStore.refresh(kinds: [.agy])
    if command != "c acp" { Support.awaitMainVoid { await refresh.value } }
    XCTAssertFalse(gate.wasCancelled)
    load(75, into: usage)
    gate.release()
    let json = try Support.awaitMain { try await request.value }
    Support.awaitMainVoid {
      await shared?.value
      await refresh.value
    }
    let quota = try XCTUnwrap(agyReport(json)["quota"])
    XCTAssertEqual(usage.calls.get().filter { $0.command == command }.count, 1)
    XCTAssertEqual(usage.calls.get().filter { $0.command == "c acp" }.count, 1)
    XCTAssertEqual(quota["pools"]?.arrayValue?.first?["fiveHour"]?["usedPercent"], .int(75))
  }
}

extension HarnessListModelsRuntimeTests {
  func testListWaitsForTheAgyWarningReplacingItsRefresh() throws {
    for cancelsWarning in [false, true] {
      let provider = StubHarnessUsageProvider()
      let runtime = makeRuntime(usage: provider)
      let store = runtime.usageStore
      let normal = AsyncGate()
      let warning = AsyncGate()
      defer {
        normal.release()
        warning.release()
        runtime.finalizeForTermination()
      }
      let commands = HarnessAgyConversationCommands()
      runtime.effectiveSettingsForWorkspace = { _ in commands.settings(first: true) }
      let adapter = try runtime.adapterResolver.resolveCommand(
        for: .agy, settings: commands.settings(first: true))
      let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: adapter))
      let front = UUID()
      let background = UUID()
      HarnessFallbackFixtures.load(agyUsage: 10, of: commands.first, from: provider, into: store)
      provider.gates.set([normal, warning])
      let request = Task { @MainActor in
        try await runtime.listModels(
          .init(cli: .agy, refresh: true), workspaceId: background, currentHub: nil)
      }
      pumpMain(
        until: {
          normal.hasEntered
            && runtime.modelCatalog(
              settings: commands.settings(first: true), workspaceId: background
            )
            .entry(for: .agy).options.map(\.value) == [Self.agyModel]
        }, "一覧のモデル確定と使用量取得の開始")
      let check = Task { @MainActor in
        await store.verifyAgyQuotaExhaustion(
          forModel: Self.agyModel, workspaceId: front, usage: usage)
      }
      pumpMain(until: { warning.hasEntered }, "警告確認の開始")
      XCTAssertTrue(normal.wasCancelled)
      if cancelsWarning {
        runtime.invalidateAdapterConfiguration(
          for: .agy,
          scope: .workspace(front, affectsFront: false, commands: .matching(commands.first)))
      }
      XCTAssertFalse(warning.wasCancelled)
      XCTAssertFalse(store.canRefreshManually)
      load(100, into: provider)
      warning.release()
      let json = try Support.awaitMain { try await request.value }
      let cli = try agyReport(json)
      XCTAssertEqual(
        cli["quota"]?["pools"]?.arrayValue?.first?["fiveHour"]?["usedPercent"], .int(100))
      XCTAssertEqual(cli["models"]?.arrayValue?.first?["exhausted"], .bool(true))
      let result = try Support.awaitMain { await check.value }
      XCTAssertEqual(result == .inconclusive, cancelsWarning)
      XCTAssertEqual(
        provider.calls.get().map(\.command), Array(repeating: commands.first, count: 3))
    }
  }
}
