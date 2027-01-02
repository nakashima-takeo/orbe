import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelProbeStoreTests {
  func testEffortFetchSeparatesWorkspacesAndCommandsAcrossAllCLIs() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let catalog = runtime.effortCatalog
    let ws1 = UUID()
    let ws2 = UUID()
    var ws1Command = "a"
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandCodex] = id == ws1 ? ws1Command : "a"
      return EffectiveSettings(layer)
    }

    let sourceWs2 = runtime.probeSource(for: .codex, workspaceId: ws2)
    let sourceWs1 = runtime.probeSource(for: .codex, workspaceId: ws1)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: nil, customAdapterCommand: "b")
    catalog.recordFetched(
      ["m": candidates(["low", "high"], recommended: "high")], for: .codex, startedAt: .now,
      source: sourceWs2)
    catalog.recordFetched(
      ["m": candidates(["medium"], recommended: "medium")], for: .codex, startedAt: .now,
      source: sourceB)
    XCTAssertEqual(
      catalog.candidates(for: sourceWs1, model: "m")?.options.map(\.value), ["low", "high"])
    XCTAssertEqual(catalog.candidates(for: sourceB, model: "m")?.options.map(\.value), ["medium"])
    XCTAssertEqual(catalog.recommendedEfforts(for: sourceWs1), ["m": "high"])
    XCTAssertEqual(catalog.recommendedEfforts(for: sourceB), ["m": "medium"])

    var observerHits = 0
    let observer = catalog.observe { kind, _, _ in
      if kind == .codex { observerHits += 1 }
    }
    defer { catalog.removeObserver(observer) }
    let revisionBefore = catalog.revision

    ws1Command = "b"
    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(ws1, affectsFront: false, commands: .matching("a")))
    XCTAssertGreaterThan(catalog.revision, revisionBefore)
    XCTAssertEqual(observerHits, 1)
    XCTAssertEqual(
      catalog.candidates(for: sourceWs2, model: "m")?.options.map(\.value), ["low", "high"])

    ws1Command = "a"
    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(ws1, affectsFront: false, commands: .matching("b")))
    let ws1Restored = runtime.probeSource(for: .codex, workspaceId: ws1)
    XCTAssertNil(catalog.candidates(for: ws1Restored, model: "m"))
    XCTAssertEqual(
      catalog.candidates(for: sourceWs2, model: "m")?.options.map(\.value), ["low", "high"])
  }

  func testReportedEffortsAreScopedPerSourceAndConnectedLookupIgnoresGeneration() throws {
    let catalog = HarnessEffortCatalog()
    let sourceA = HarnessProbeSource(kind: .claude, customAdapterCommand: "a")
    let sourceB = HarnessProbeSource(kind: .claude, customAdapterCommand: "b")
    catalog.record(
      .reported(
        kind: .claude, model: "m", effort: reported([("medium", nil), ("xhigh", nil)]),
        connectedAt: .now, source: sourceA))
    XCTAssertEqual(
      catalog.candidates(for: sourceA, model: "m")?.options.map(\.value), ["medium", "xhigh"])
    XCTAssertNil(catalog.candidates(for: sourceB, model: "m"))

    let gen1 = HarnessProbeSource(
      kind: .claude, customAdapterCommand: "a", globalGeneration: 1)
    let connected = HarnessProbeSource(
      kind: .claude, customAdapterCommand: "a", globalGeneration: 0)
    catalog.recordFetched(
      ["m": candidates(["low", "high"], recommended: "high")], for: .claude, startedAt: .now,
      source: gen1)
    XCTAssertNil(catalog.candidates(for: connected, model: "m"))
    XCTAssertEqual(catalog.connectedCandidates(for: connected, model: "m")?.recommended, "high")
    XCTAssertEqual(catalog.recommendedEfforts(forConnected: connected), ["m": "high"])
  }

  func testInstallationInvalidationPreservesCustomCommandConnectedRecommendations() {
    let catalog = HarnessEffortCatalog()
    let managed = HarnessProbeSource(kind: .codex, customAdapterCommand: nil)
    let custom = HarnessProbeSource(kind: .codex, customAdapterCommand: "custom-codex")
    let managedAgy = HarnessProbeSource(kind: .agy, customAdapterCommand: nil)
    let customAgy = HarnessProbeSource(kind: .agy, customAdapterCommand: "custom-agy")
    catalog.recordFetched(
      ["m": candidates(["low", "high"], recommended: "high")], for: .codex, startedAt: .now,
      source: managed)
    catalog.recordFetched(
      ["m": candidates(["low", "medium"], recommended: "medium")], for: .codex, startedAt: .now,
      source: custom)
    catalog.record(
      .reported(
        kind: .codex, model: "m", effort: reported([("high", nil)]),
        connectedAt: .now, source: managed))
    catalog.record(
      .reported(
        kind: .codex, model: "m", effort: reported([("medium", nil)]),
        connectedAt: .now, source: custom))
    catalog.record(.opened(source: managedAgy, effort: "low"))
    catalog.record(.opened(source: customAgy, effort: "high"))

    catalog.markUnfetched(for: .codex, scope: .installation)
    catalog.markUnfetched(for: .agy, scope: .installation)

    XCTAssertNil(catalog.connectedCandidates(for: managed, model: "m"))
    XCTAssertTrue(catalog.recommendedEfforts(forConnected: managed).isEmpty)
    XCTAssertEqual(catalog.recommendedEfforts(forConnected: custom), ["m": "medium"])
    XCTAssertEqual(catalog.connectedCandidates(for: custom, model: "m")?.recommended, "medium")
    XCTAssertNil(catalog.openingEffort(for: managedAgy))
    XCTAssertEqual(catalog.openingEffort(for: customAgy), "high")
  }

  func testAlreadyAvailableResultExposesEffortsAndProbeModelsMatchesScopedCwd() throws {
    let effortMap = ["m": candidates(["low", "high"])]
    let already = HarnessModelProbeResult.alreadyAvailable(nil, efforts: effortMap)
    XCTAssertEqual(already.efforts, effortMap)

    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let workspace = UUID()
    let folder = TestScratch.caseDir.path
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = "agy --mode acp"
      return EffectiveSettings(layer)
    }
    let scoped = runtime.probeSource(for: .agy, workspaceId: workspace, cwd: folder)
    let reason = L10n.string(.harnessModelProbeUnknownTarget, .ja)
    provider.outcomes.set([.agy: .unavailable(reason)])
    let response = try HarnessEngineTestSupport.awaitMain {
      await runtime.probeModels(from: scoped, condition: .always)
    }
    XCTAssertEqual(response.result, .failed(reason, key: .harnessModelProbeUnknownTarget))
  }

  func testWorkspaceInvalidationPreservesOtherWorkspaceProbesAndEffortQueries() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let wsA = UUID()
    let wsB = UUID()
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandCodex] = "shared-codex"
      return EffectiveSettings(layer)
    }
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    let offered = HarnessModelChoice(
      configId: "model", currentValue: "gpt-5",
      options: [HarnessACPSelectOption(value: "gpt-5", name: "gpt-5")])
    provider.outcomes.set([
      .codex: .fetched(
        choice: offered, origin: .acp, efforts: ["gpt-5": candidates(["low", "high"])])
    ])

    let sourceA = runtime.probeSource(for: .codex, workspaceId: wsA)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: wsB)
    let taskA = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: sourceA, condition: .always)
    }
    let taskB = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: sourceB, condition: .always)
    }
    pumpMain(until: { gate.hasEntered })

    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(wsA, affectsFront: false, commands: .matching("shared-codex")))
    XCTAssertFalse(gate.wasCancelled)
    XCTAssertEqual(runtime.modelProbeStore.status(for: sourceB), .fetching)

    gate.release()
    let responseA = try HarnessEngineTestSupport.awaitMain { await taskA.value }
    let responseB = try HarnessEngineTestSupport.awaitMain { await taskB.value }
    XCTAssertEqual(
      responseA.validated(for: runtime.probeSource(for: .codex, workspaceId: wsA)), .invalidated)
    XCTAssertEqual(
      responseB.validated(for: runtime.probeSource(for: .codex, workspaceId: wsB)),
      .fetched(offered, origin: .acp, efforts: ["gpt-5": candidates(["low", "high"])]))
    XCTAssertNil(
      runtime.hubRegistry.cachedModelChoice(
        for: .codex, validFor: runtime.probeSource(for: .codex, workspaceId: wsA)))
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(
        for: .codex, validFor: runtime.probeSource(for: .codex, workspaceId: wsB)), offered)
    XCTAssertTrue(
      runtime.effortCatalog.fetchedCandidates(
        for: runtime.probeSource(for: .codex, workspaceId: wsA)
      ).isEmpty)
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(
        for: runtime.probeSource(for: .codex, workspaceId: wsB)
      )["gpt-5"]?.options.map(\.value), ["low", "high"])
    try assertWorkspaceEffortQueriesIsolated(in: runtime, wsA: wsA, wsB: wsB)
  }

  private func assertWorkspaceEffortQueriesIsolated(
    in runtime: HarnessRuntime, wsA: UUID, wsB: UUID
  ) throws {
    runtime.modelProbeStore.canLaunchCLI = { _ in true }
    provider.cliEfforts.set(["gpt-5": "high"])
    let gates = [AsyncGate(), AsyncGate(), AsyncGate()]
    defer { for gate in gates { gate.release() } }
    provider.cliEffortGates.set(gates)
    let folder = TestScratch.caseDir.path
    let fallback = candidates(["low", "high"])
    func start(_ command: String, _ workspace: UUID, _ gate: AsyncGate) -> Task<String?, Never> {
      let task = Task { @MainActor in
        await runtime.modelProbeStore.fetchCLIEffort(
          for: .codex, model: "gpt-5", folder: folder,
          customAdapterCommand: .some(command), workspaceId: workspace, fallback: fallback)
      }
      pumpMain(until: { gate.hasEntered })
      return task
    }
    let effortA = start("shared-codex", wsA, gates[0])
    let effortB = start("shared-codex", wsB, gates[1])
    let effortOther = start("other-codex", wsA, gates[2])

    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(wsA, affectsFront: false, commands: .matching("shared-codex")))
    XCTAssertEqual(gates.map(\.wasCancelled), [true, false, false])

    gates[1].release()
    gates[2].release()
    XCTAssertNil(try HarnessEngineTestSupport.awaitMain { await effortA.value })
    XCTAssertEqual(try HarnessEngineTestSupport.awaitMain { await effortB.value }, "high")
    XCTAssertEqual(try HarnessEngineTestSupport.awaitMain { await effortOther.value }, "high")
  }

  func testRejoiningExpiredRunningProbeWaitsForCompletionAndReprobesFreshResult() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let (wsA, wsB) = (UUID(), UUID())
    var wsACommand = "cmd-a"
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandCodex] = id == wsA ? wsACommand : "cmd-a"
      return EffectiveSettings(layer)
    }
    let gates = [AsyncGate(), AsyncGate()]
    defer { for gate in gates { gate.release() } }
    provider.gates.set(gates)
    let oldChoice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-old", options: [.init(value: "gpt-old", name: "Old")])
    let newChoice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-new", options: [.init(value: "gpt-new", name: "New")])
    let oldEfforts = ["gpt-old": candidates(["low"])]
    let newEfforts = ["gpt-new": candidates(["medium", "high"])]
    provider.outcomes.set([.codex: .fetched(choice: oldChoice, origin: .acp, efforts: oldEfforts)])

    let initialA = runtime.probeSource(for: .codex, workspaceId: wsA)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: wsB)
    let taskA1 = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: initialA, condition: .always)
    }
    let taskB = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: sourceB, condition: .always)
    }
    pumpMain(until: { gates[0].hasEntered })

    for (next, previous) in [("cmd-b", "cmd-a"), ("cmd-a", "cmd-b")] {
      wsACommand = next
      runtime.invalidateAdapterConfiguration(
        for: .codex, scope: .workspace(wsA, affectsFront: false, commands: .matching(previous)))
    }
    let restoredA = runtime.probeSource(for: .codex, workspaceId: wsA)
    let taskA2 = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: restoredA, condition: .modelsMissing)
    }
    XCTAssertFalse(gates[0].wasCancelled)
    XCTAssertFalse(gates[1].hasEntered)

    gates[0].release()
    XCTAssertEqual(
      try HarnessEngineTestSupport.awaitMain { await taskA1.value }.validated(for: restoredA),
      .invalidated)
    XCTAssertEqual(
      try HarnessEngineTestSupport.awaitMain { await taskB.value }.validated(for: sourceB),
      .fetched(oldChoice, origin: .acp, efforts: oldEfforts))

    provider.outcomes.set([.codex: .fetched(choice: newChoice, origin: .acp, efforts: newEfforts)])
    pumpMain(until: { gates[1].hasEntered })
    gates[1].release()
    XCTAssertEqual(
      try HarnessEngineTestSupport.awaitMain { await taskA2.value }.validated(for: restoredA),
      .fetched(newChoice, origin: .acp, efforts: newEfforts))
    XCTAssertEqual(provider.calls.get().count, 2)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: restoredA), newChoice)
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(for: restoredA)["gpt-new"]?.options.map(\.value),
      ["medium", "high"])
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceB), newChoice)
  }

  func testCancellingInstallWaitClearsWaiterWithoutLaunchingProbeAfterInstall() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    let installGate = AsyncGate()
    defer { installGate.release() }
    let install = Task { _ = await installGate.wait() }
    store.installTask = { _ in install }

    let waiter = Task { @MainActor in
      await store.fetchModelsAfterInstall(for: .codex, condition: .always)
    }
    pumpMain(until: { store.status(for: .codex) == .fetching })
    waiter.cancel()
    let response = try HarnessEngineTestSupport.awaitMain { await waiter.value }
    XCTAssertEqual(response.result, .failed(HarnessMessages.modelProbeCancelled))
    XCTAssertEqual(store.status(for: .codex), .idle)

    installGate.release()
    HarnessEngineTestSupport.awaitMainVoid { await install.value }
    XCTAssertTrue(provider.calls.get().isEmpty)
  }
}
