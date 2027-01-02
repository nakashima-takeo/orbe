import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelCatalogTests {
  func testCacheValidityScopeTransitionsSubtractingAndIntersects() {
    let (wsA, wsB, wsC) = (UUID(), UUID(), UUID())
    var scope = HarnessCacheValidityScope.all
    XCTAssertFalse(scope.isEmpty)
    XCTAssertTrue(scope.contains(nil))
    XCTAssertTrue(scope.contains(wsA))

    scope.expire(for: .workspace(wsA, affectsFront: false))
    XCTAssertEqual(scope, .except([wsA]))
    XCTAssertFalse(scope.contains(wsA))
    XCTAssertTrue(scope.contains(wsB))
    XCTAssertTrue(scope.contains(nil))

    scope.expire(
      for: .globalCommand(
        affectedWorkspaces: [wsC], retainedWorkspaces: [wsA, wsB, wsC], affectsFront: true))
    XCTAssertEqual(scope, .only([wsB, wsC]))
    XCTAssertFalse(scope.contains(wsA))
    XCTAssertTrue(scope.contains(wsB))
    XCTAssertFalse(scope.contains(nil))

    scope.expire(
      for: .globalCommand(
        affectedWorkspaces: [wsC], retainedWorkspaces: [wsB], affectsFront: true))
    XCTAssertEqual(scope, .only([wsB]))

    scope.expire(for: .workspace(wsB, affectsFront: false))
    XCTAssertEqual(scope, .only([]))
    XCTAssertTrue(scope.isEmpty)

    var installed = HarnessCacheValidityScope.all
    installed.expire(for: .installation)
    XCTAssertTrue(installed.isEmpty)

    XCTAssertEqual(
      HarnessCacheValidityScope.except([wsA]).subtracting(.except([wsA, wsB])), .only([wsB]))
    XCTAssertEqual(
      HarnessCacheValidityScope.except([wsA]).subtracting(.only([wsB])), .except([wsA, wsB]))
    XCTAssertEqual(
      HarnessCacheValidityScope.only([wsA, wsB]).subtracting(.except([wsB])), .only([wsB]))
    XCTAssertEqual(
      HarnessCacheValidityScope.only([wsA, wsB]).subtracting(.only([wsA])), .only([wsB]))

    XCTAssertTrue(HarnessCacheValidityScope.except([wsA]).intersects(.except([wsB])))
    XCTAssertTrue(HarnessCacheValidityScope.except([wsA]).intersects(.only([wsA, wsB])))
    XCTAssertFalse(HarnessCacheValidityScope.except([wsA]).intersects(.only([wsA])))
    XCTAssertFalse(HarnessCacheValidityScope.only([wsA]).intersects(.except([wsA])))
    XCTAssertTrue(HarnessCacheValidityScope.only([wsA, wsB]).intersects(.only([wsB, wsC])))
    XCTAssertFalse(HarnessCacheValidityScope.only([wsA]).intersects(.only([wsB])))
    XCTAssertFalse(HarnessCacheValidityScope.only([]).intersects(.all))
  }

  func testCliModelsProbePreservesOtherWorkspaceAuthoritativeCacheAndPiggybackDetail() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let (wsA, wsB, wsC) = (UUID(), UUID(), UUID())
    let cmd = "agy --mode acp"
    let sourceA = runtime.probeSource(for: .agy, workspaceId: wsA, customAdapterCommand: cmd)
    let sourceB = runtime.probeSource(for: .agy, workspaceId: wsB, customAdapterCommand: cmd)
    let sourceC = runtime.probeSource(for: .agy, workspaceId: wsC, customAdapterCommand: cmd)

    let authoritative = HarnessModelChoice(
      configId: "model", currentValue: "gemini-pro",
      options: [.init(value: "gemini-pro", name: "Pro")])
    runtime.hubRegistry.recordSessionModelChoice(
      authoritative, from: sourceB, validity: .only([wsB]))
    let reported = HarnessReportedEffort([
      HarnessACPConfigOption(
        id: "effort", name: "Effort", category: "thought_level", currentValue: "high",
        options: [.init(value: "high", name: "High", description: "深い推論")])
    ])
    runtime.effortCatalog.record(
      .reported(
        kind: .agy, model: "gemini-pro", effort: reported, connectedAt: .now, source: sourceB,
        validity: .only([wsB])))

    let cliModelsChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [.init(value: "gemini-pro", name: "Pro"), .init(value: "gemini-flash", name: "F")])
    XCTAssertEqual(
      runtime.hubRegistry.commitModelCache(
        kind: .agy, choice: cliModelsChoice, origin: .cliModels, source: sourceA, validity: .all),
      .saved)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .agy, validFor: sourceB), authoritative)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .agy, validFor: sourceA), cliModelsChoice)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .agy, validFor: sourceC), cliModelsChoice)

    try assertPiggybackProbePreservesWsBAuthoritativeCacheAndDetails(
      runtime: runtime, provider: provider, workspaces: (wsA, wsB), cmd: cmd,
      authoritative: authoritative)
  }

  private func assertPiggybackProbePreservesWsBAuthoritativeCacheAndDetails(
    runtime: HarnessRuntime, provider: StubHarnessModelProbeProvider,
    workspaces: (a: UUID, b: UUID), cmd: String, authoritative: HarnessModelChoice
  ) throws {
    let (wsA, wsB) = workspaces
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    let probedChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [.init(value: "gemini-pro", name: "Pro")])
    let probedEfforts: [String: HarnessEffortCandidates] = [
      "gemini-pro": .init(
        options: [.init(value: "high", detail: nil)], recommended: "high", isFetched: true)
    ]
    provider.outcomes.set([
      .agy: .fetched(choice: probedChoice, origin: .cliModels, efforts: probedEfforts)
    ])

    let sourceA = runtime.probeSource(for: .agy, workspaceId: wsA, customAdapterCommand: cmd)
    let sourceB = runtime.probeSource(for: .agy, workspaceId: wsB, customAdapterCommand: cmd)
    let taskA = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: sourceA, condition: .always)
    }
    let taskB = Task { @MainActor in
      await runtime.modelProbeStore.fetchModels(from: sourceB, condition: .always)
    }
    pumpMain(until: { gate.hasEntered })

    runtime.invalidateAdapterConfiguration(
      for: .agy,
      scope: .globalCommand(
        affectedWorkspaces: [wsA], retainedWorkspaces: [wsB], affectsFront: true,
        commands: .matching(cmd)))
    gate.release()
    _ = try HarnessEngineTestSupport.awaitMain { await taskA.value }
    _ = try HarnessEngineTestSupport.awaitMain { await taskB.value }

    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .agy, validFor: sourceB), authoritative)
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(for: sourceB)["gemini-pro"]?.options.first?.detail,
      "深い推論")

    let freshA = runtime.probeSource(for: .agy, workspaceId: wsA, customAdapterCommand: cmd)
    runtime.effortCatalog.recordFetched(
      ["gemini-pro": .init(options: [.init(value: "high", detail: nil)], recommended: "high")],
      for: .agy, startedAt: .now, source: freshA, validity: .only([wsA]))
    XCTAssertNil(
      runtime.effortCatalog.fetchedCandidates(for: freshA)["gemini-pro"]?.options.first?.detail)
  }

  func testNarrowDelayedProbeDoesNotEraseNewerAllValidityModelAndEffortCaches() {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    let (wsA, wsB, wsC) = (UUID(), UUID(), UUID())
    let cmd = "shared-codex"
    let sourceA = runtime.probeSource(for: .codex, workspaceId: wsA, customAdapterCommand: cmd)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: wsB, customAdapterCommand: cmd)
    let sourceC = runtime.probeSource(for: .codex, workspaceId: wsC, customAdapterCommand: cmd)

    let olderStart = ContinuousClock.now
    let newerStart = olderStart + .seconds(5)
    let newerChoice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-new",
      options: [.init(value: "gpt-new", name: "New")])
    let olderChoice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-old",
      options: [.init(value: "gpt-old", name: "Old")])

    runtime.hubRegistry.recordSessionModelChoice(
      newerChoice, from: sourceA, validity: .all, recordedAt: newerStart)
    XCTAssertEqual(
      runtime.hubRegistry.commitModelCache(
        kind: .codex, choice: olderChoice, origin: .acp, source: sourceB, validity: .only([wsB]),
        startedAt: olderStart),
      .preservedAuthoritative)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceA), newerChoice)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceC), newerChoice)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceB), newerChoice)

    runtime.effortCatalog.recordFetched(
      ["gpt-new": .init(options: [.init(value: "high", detail: nil)], recommended: "high")],
      for: .codex, startedAt: newerStart, source: sourceA, validity: .all)
    runtime.effortCatalog.recordFetched(
      ["gpt-old": .init(options: [.init(value: "low", detail: nil)], recommended: "low")],
      for: .codex, startedAt: olderStart, source: sourceB, validity: .only([wsB]))
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(for: sourceA)["gpt-new"]?.recommended, "high")
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(for: sourceC)["gpt-new"]?.recommended, "high")
    XCTAssertEqual(
      runtime.effortCatalog.fetchedCandidates(for: sourceB)["gpt-new"]?.recommended, "high")
    XCTAssertNil(runtime.effortCatalog.fetchedCandidates(for: sourceB)["gpt-old"])

    let wsD = UUID()
    let sourceD = runtime.probeSource(for: .codex, workspaceId: wsD, customAdapterCommand: "other")
    let wsE = UUID()
    let sourceE = runtime.probeSource(for: .codex, workspaceId: wsE, customAdapterCommand: "other")
    runtime.hubRegistry.recordSessionModelChoice(
      newerChoice, from: sourceD, validity: .only([wsD]), recordedAt: newerStart)
    XCTAssertEqual(
      runtime.hubRegistry.commitModelCache(
        kind: .codex, choice: olderChoice, origin: .acp, source: sourceE,
        validity: .only([wsD, wsE]), startedAt: olderStart),
      .saved)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceD), newerChoice)
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceE), olderChoice)
  }

  func testOutdatedLiveSessionModelSwitchDoesNotReviveCachesOrLeakLiveModelsToOtherWorkspaces()
    throws
  {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let (wsA, wsB, wsC) = (UUID(), UUID(), UUID())
    let cmdA =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex --add-model gpt-a --add-model gpt-b"
    let adapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: [
        "--cli-style", "codex", "--add-model", "gpt-a", "--add-model", "gpt-b",
        "--efforts-json",
        "{\"gpt-a\":{\"values\":[\"low\",\"high\"]},\"gpt-b\":{\"values\":[\"medium\",\"xhigh\"]}}",
      ],
      customAdapterCommand: cmdA)
    let hubB = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: wsB, kind: .codex, model: "gpt-a", launcher: { _ in adapter }))
    }

    try assertOutdatedSessionAfterGlobalAndWorkspaceExpiry(
      runtime: runtime, hubB: hubB, workspaces: [wsA, wsB, wsC], cmdA: cmdA)
  }

  private func assertOutdatedSessionAfterGlobalAndWorkspaceExpiry(
    runtime: HarnessRuntime, hubB: HarnessHub, workspaces: [UUID], cmdA: String
  ) throws {
    let (wsA, wsB, wsC) = (workspaces[0], workspaces[1], workspaces[2])
    runtime.invalidateAdapterConfiguration(
      for: .codex,
      scope: .globalCommand(
        affectedWorkspaces: [wsA], retainedWorkspaces: [wsB], affectsFront: true,
        commands: .matching(cmdA)))
    let sourceA = runtime.probeSource(for: .codex, workspaceId: wsA, customAdapterCommand: cmdA)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: wsB, customAdapterCommand: cmdA)
    let sourceC = runtime.probeSource(for: .codex, workspaceId: wsC, customAdapterCommand: cmdA)

    let switched = try HarnessEngineTestSupport.awaitMain {
      await hubB.setModel("gpt-b", origin: .manual)
    }
    XCTAssertEqual(switched, .switched("gpt-b"))
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceA))
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceC))
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceB)?.currentValue, "gpt-b")
    XCTAssertNil(runtime.effortCatalog.candidates(for: sourceA, model: "gpt-b"))
    XCTAssertNil(runtime.effortCatalog.candidates(for: sourceC, model: "gpt-b"))
    XCTAssertEqual(
      runtime.effortCatalog.candidates(for: sourceB, model: "gpt-b")?.options.map(\.value),
      ["medium", "xhigh"])
    XCTAssertEqual(
      HarnessModelCatalog.resolveOptions(
        for: .codex, hubRegistry: runtime.hubRegistry, currentHub: nil, source: sourceA
      ).source, .none)
    XCTAssertEqual(
      HarnessModelCatalog.resolveOptions(
        for: .codex, hubRegistry: runtime.hubRegistry, currentHub: nil, source: sourceB
      ).source, .live)
    XCTAssertNil(runtime.hubRegistry.liveModelChoice(for: .codex, validFor: sourceA))
    XCTAssertNotNil(runtime.hubRegistry.liveModelChoice(for: .codex, validFor: sourceB))

    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(wsB, affectsFront: true, commands: .matching(cmdA)))
    let switchedBack = try HarnessEngineTestSupport.awaitMain {
      await hubB.setModel("gpt-a", origin: .manual)
    }
    XCTAssertEqual(switchedBack, .switched("gpt-a"))
    XCTAssertNil(runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: sourceB))
    XCTAssertNil(runtime.effortCatalog.candidates(for: sourceB, model: "gpt-a"))
    XCTAssertEqual(
      runtime.effortCatalog.connectedCandidates(for: sourceB, model: "gpt-a")?.options.map(\.value),
      ["low", "high"])
    XCTAssertEqual(
      HarnessModelCatalog.resolveOptions(
        for: .codex, hubRegistry: runtime.hubRegistry, currentHub: nil, source: sourceB
      ).source, .none)
    XCTAssertEqual(
      HarnessModelCatalog.resolveOptions(
        for: .codex, hubRegistry: runtime.hubRegistry, currentHub: hubB, source: nil
      ).source, .live)
    XCTAssertEqual(
      HarnessModelCatalog.resolveOptions(
        for: .codex, hubRegistry: runtime.hubRegistry, currentHub: hubB, source: sourceB
      ).source, .none)
  }
}
