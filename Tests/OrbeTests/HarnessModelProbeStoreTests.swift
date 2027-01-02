import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessModelProbeStoreTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  let provider = StubHarnessModelProbeProvider()

  func openRuntime() -> HarnessRuntime {
    HarnessModelProbeProviderFactory.makeOverride = { [provider] in provider }
    return HarnessRuntime.open(for: .absentOrEmpty)
  }

  private func choice(_ current: String, _ values: [String]) -> HarnessModelChoice {
    HarnessModelChoice(
      configId: "model", currentValue: current,
      options: values.map { HarnessACPSelectOption(value: $0, name: $0) })
  }

  private func fetch(
    _ runtime: HarnessRuntime,
    _ kind: HarnessAgentKind,
    command: String?? = nil,
    force: Bool = false
  ) -> Task<HarnessModelProbeResult, Never> {
    Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(
        for: kind, customAdapterCommand: command,
        condition: force ? .always : .modelsMissing)
    }
  }

  private func value(_ task: Task<HarnessModelProbeResult, Never>) throws
    -> HarnessModelProbeResult
  {
    try Support.awaitMain { await task.value }
  }

  func testFetchedCandidatesAreCachedAndFailureStaysPerKind() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let codex = choice("gpt-5.4", ["gpt-5.4", "gpt-5.2"])
    provider.outcomes.set([
      .codex: .fetched(choice: codex, origin: .acp), .claude: .failed("応答がありません。"),
    ])

    XCTAssertEqual(try value(fetch(runtime, .codex)), .fetched(codex))
    XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: .codex), codex)
    XCTAssertEqual(runtime.modelProbeStore.status(for: .codex), .idle)

    XCTAssertEqual(try value(fetch(runtime, .claude)), .failed("応答がありません。"))
    XCTAssertEqual(runtime.modelProbeStore.status(for: .claude), .failed("応答がありません。"))
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .claude))
  }

  func testFailureClearsWhenCandidatesArriveOtherwise() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    provider.outcomes.set([.codex: .failed("未ログインです。"), .agy: .failed("応答がありません。")])
    _ = try value(fetch(runtime, .codex))
    _ = try value(fetch(runtime, .agy))
    XCTAssertEqual(runtime.modelProbeStore.status(for: .codex), .failed("未ログインです。"))

    runtime.hubRegistry.recordSessionModelChoice(
      HarnessModelChoice(configId: "model", currentValue: "", options: []),
      from: .init(kind: .codex, customAdapterCommand: nil))
    XCTAssertEqual(
      runtime.modelProbeStore.status(for: .codex), .failed("未ログインです。"), "候補が空なら解かない")
    runtime.hubRegistry.recordSessionModelChoice(
      choice("gpt-5.4", ["gpt-5.4"]), from: .init(kind: .codex, customAdapterCommand: nil))
    XCTAssertEqual(runtime.modelProbeStore.status(for: .codex), .idle)

    let gemini = choice("gemini-3-pro", ["gemini-3-pro"])
    runtime.hubRegistry.commitModelCache(
      kind: .agy, choice: gemini, origin: .acp,
      source: runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: nil))
    XCTAssertEqual(try value(fetch(runtime, .agy)), .alreadyAvailable(gemini, efforts: [:]))
    XCTAssertEqual(runtime.modelProbeStore.status(for: .agy), .idle)
  }

  func testModelReportsClearOnlyTheFailureOfTheirOwnTarget() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    provider.outcomes.set([.agy: .failed("取得失敗")])
    let commands = HarnessAgyConversationCommands()
    let a = runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: commands.first)
    let b = runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: commands.second)
    _ = try value(fetch(runtime, .agy, command: commands.first))
    _ = try value(fetch(runtime, .agy, command: commands.second))
    let model = choice("x", ["x"])
    runtime.hubRegistry.recordSessionModelChoice(model, from: b)
    XCTAssertEqual(runtime.modelProbeStore.status(for: a), .failed("取得失敗"))
    XCTAssertEqual(runtime.modelProbeStore.status(for: b), .idle)
    runtime.hubRegistry.recordSessionModelChoice(model, from: a)
    XCTAssertEqual(runtime.modelProbeStore.status(for: a), .idle)
  }

  func testAdapterMutationRecordsFailureWithoutProbing() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    runtime.modelProbeStore.isAdapterMutating = { $0 == .codex }

    XCTAssertEqual(
      try value(fetch(runtime, .codex)), .failed(HarnessMessages.modelProbeAdapterMutating))
    XCTAssertEqual(
      runtime.modelProbeStore.status(for: .codex),
      .failed(HarnessMessages.modelProbeAdapterMutating))
    XCTAssertTrue(provider.calls.get().isEmpty)
  }

  func testModelsMissingAndAlreadyAvailableUseOnlyTheRequestedCommand() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    for (command, id) in [("a acp", "x"), ("b acp", "y")] {
      let offered = choice("", [id])
      provider.outcomes.set([.agy: .fetched(choice: offered, origin: .cliModels)])
      XCTAssertEqual(
        try value(fetch(runtime, .agy, command: command)), .fetched(offered, origin: .cliModels))
      XCTAssertEqual(
        try value(fetch(runtime, .agy, command: command)), .alreadyAvailable(offered, efforts: [:]))
    }
    XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", "b acp"])
  }

  func testConcurrentFetchesShareOneProbePerAdapterCommand() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let gates = [AsyncGate(), AsyncGate()]
    provider.gates.set(gates)
    provider.outcomes.set([.codex: .fetched(choice: choice("a", ["a"]), origin: .acp)])

    let first = fetch(runtime, .codex)
    let joined = fetch(runtime, .codex)
    let otherWorkspace = fetch(runtime, .codex, command: .some("ws-codex-acp"))
    pumpMain(until: { gates.allSatisfy(\.hasEntered) })
    gates.forEach { $0.release() }
    _ = try [first, joined, otherWorkspace].map(value)

    let commands = provider.calls.get().map { $0.command ?? "" }
    XCTAssertEqual(commands.sorted(), ["", "ws-codex-acp"])
  }

  func testFetchesWaitingForAnInstallFollowTheirOwnConditions() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    let models = choice("a", ["a"])
    runtime.hubRegistry.commitModelCache(
      kind: .codex, choice: models, origin: .acp,
      source: runtime.probeSource(for: .codex, workspaceId: nil, customAdapterCommand: nil))
    provider.outcomes.set([.codex: .fetched(choice: models, origin: .acp)])
    let (installGate, probeGate) = (AsyncGate(), AsyncGate())
    provider.gates.set([probeGate])
    let install = Task { _ = await installGate.wait() }
    var waitingCount = 0
    store.installTask = { _ in
      waitingCount += 1
      return install
    }
    let conditions: [HarnessModelProbeCondition] = [
      .modelsMissing, .always, .effortsMissing(model: "a"),
    ]
    let fetches = conditions.map { condition in
      Task { @MainActor in
        await store.fetchModelsAfterInstall(for: .codex, condition: condition).result
      }
    }
    pumpMain(until: { waitingCount == conditions.count })
    let other = runtime.probeSource(
      for: .codex, workspaceId: nil, customAdapterCommand: "other acp")
    XCTAssertEqual(store.status(for: other), .idle)
    XCTAssertEqual(store.status(for: .codex), .fetching)
    XCTAssertTrue(provider.calls.get().isEmpty)

    installGate.release()
    pumpMain(until: { probeGate.hasEntered })
    XCTAssertEqual(store.status(for: other), .idle)
    XCTAssertEqual(store.status(for: .codex), .fetching)
    probeGate.release()
    let results = try fetches.map(value)

    XCTAssertEqual(Array(results.dropFirst()), [.fetched(models), .fetched(models)])
    XCTAssertEqual(provider.calls.get().count, 1)
    XCTAssertEqual(store.status(for: .codex), .idle)
  }

  func testProbingKindIsAdapterInUseUntilReclaimed() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let gate = AsyncGate()
    provider.gates.set([gate])

    let task = fetch(runtime, .codex)
    pumpMain(until: { gate.hasEntered })
    XCTAssertTrue(runtime.adapterManager.isKindInUse(.codex))
    XCTAssertTrue(runtime.needsDeferredShutdown)

    gate.release()
    _ = try value(task)
    XCTAssertFalse(runtime.adapterManager.isKindInUse(.codex))
  }

  func testAdapterConfigurationChangeDiscardsInFlightResult() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let gate = AsyncGate()
    provider.gates.set([gate])
    provider.outcomes.set([.codex: .fetched(choice: choice("old", ["old"]), origin: .acp)])

    let task = fetch(runtime, .codex)
    pumpMain(until: { gate.hasEntered })
    runtime.invalidateAdapterConfiguration(for: .codex)
    gate.release()
    _ = try value(task)

    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .codex))
    XCTAssertEqual(runtime.modelProbeStore.status(for: .codex), .idle)
  }

  func testForcedAgyFetchUpdatesEffortsButKeepsTheAuthoritativeModels() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let approx = choice("", ["gemini-3-pro", "gemini-3-flash"])
    provider.outcomes.set([.agy: .fetched(choice: approx, origin: .cliModels)])
    XCTAssertEqual(
      try value(fetch(runtime, .agy, force: true)), .fetched(approx, origin: .cliModels))

    let authoritative = choice("gemini-3-pro", ["gemini-3-pro"])
    let efforts = HarnessEffortCandidates(
      options: [HarnessEffortOption(value: "high", detail: nil)], recommended: nil, isFetched: true)
    provider.outcomes.set([
      .agy: .fetched(choice: approx, origin: .cliModels, efforts: ["gemini-3-pro": efforts])
    ])
    let agySource = runtime.probeSource(for: .agy, workspaceId: nil, customAdapterCommand: nil)
    runtime.hubRegistry.commitModelCache(
      kind: .agy, choice: authoritative, origin: .acp, source: agySource)
    XCTAssertEqual(
      try value(fetch(runtime, .agy, force: true)),
      .fetched(approx, origin: .cliModels, efforts: ["gemini-3-pro": efforts]))
    XCTAssertEqual(provider.calls.get().count, 2)
    XCTAssertEqual(
      runtime.effortCatalog.candidates(for: agySource, model: "gemini-3-pro"), efforts)
    XCTAssertEqual(
      runtime.hubRegistry.commitModelCache(kind: .agy, choice: approx, origin: .cliModels),
      .preservedAuthoritative)
    XCTAssertEqual(runtime.hubRegistry.cachedModelChoice(for: .agy), authoritative)
  }
}
