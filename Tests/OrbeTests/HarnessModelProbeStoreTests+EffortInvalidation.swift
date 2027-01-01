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

    let sourceA = runtime.probeSource(for: .codex, workspaceId: ws1)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: nil, customAdapterCommand: "b")
    catalog.recordFetched(
      ["m": candidates(["low", "high"], recommended: "high")], for: .codex, startedAt: .now,
      source: sourceA)
    catalog.recordFetched(
      ["m": candidates(["medium"], recommended: "medium")], for: .codex, startedAt: .now,
      source: sourceB)
    XCTAssertEqual(
      catalog.candidates(for: sourceA, model: "m")?.options.map(\.value), ["low", "high"])
    XCTAssertEqual(catalog.candidates(for: sourceB, model: "m")?.options.map(\.value), ["medium"])
    XCTAssertEqual(catalog.recommendedEfforts(for: sourceA), ["m": "high"])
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
    let ws2Source = runtime.probeSource(for: .codex, workspaceId: ws2)
    XCTAssertEqual(
      catalog.candidates(for: ws2Source, model: "m")?.options.map(\.value), ["low", "high"])

    ws1Command = "a"
    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(ws1, affectsFront: false, commands: .matching("b")))
    let ws1Restored = runtime.probeSource(for: .codex, workspaceId: ws1)
    XCTAssertNil(catalog.candidates(for: ws1Restored, model: "m"))
    XCTAssertEqual(
      catalog.candidates(for: ws2Source, model: "m")?.options.map(\.value), ["low", "high"])
  }

  func testRestoredFetchedEffortsAllowReportedUpdatesPerSourceAndConnectedLookupIgnoresGeneration()
    throws
  {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    runtime.effortCatalog.recordFetched(
      ["m": candidates(["low", "high"], recommended: "high")], for: .claude, startedAt: .now)
    let restored = HarnessEffortCatalog(store: runtime.conversationStore)
    let sourceA = HarnessProbeSource(kind: .claude, customAdapterCommand: "a")
    let sourceB = HarnessProbeSource(kind: .claude, customAdapterCommand: "b")
    restored.record(
      .reported(
        kind: .claude, model: "m", effort: reported([("medium", nil), ("xhigh", nil)]),
        connectedAt: .now, source: sourceA))
    XCTAssertEqual(
      restored.candidates(for: sourceA, model: "m")?.options.map(\.value), ["medium", "xhigh"])
    XCTAssertNil(restored.candidates(for: sourceB, model: "m"))

    let gen1 = HarnessProbeSource(
      kind: .claude, customAdapterCommand: "a", globalGeneration: 1)
    let connected = HarnessProbeSource(
      kind: .claude, customAdapterCommand: "a", globalGeneration: 0)
    restored.recordFetched(
      ["m": candidates(["low", "high"], recommended: "high")], for: .claude, startedAt: .now,
      source: gen1)
    XCTAssertNil(restored.candidates(for: connected, model: "m"))
    XCTAssertEqual(restored.connectedCandidates(for: connected, model: "m")?.recommended, "high")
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
    let scoped = runtime.probeSource(for: .agy, workspaceId: workspace).inDirectory(folder)
    provider.outcomes.set([.agy: .unavailable(L10n.string(.harnessModelProbeUnknownTarget, .ja))])
    let response = try HarnessEngineTestSupport.awaitMain {
      await runtime.probeModels(from: scoped, condition: .always)
    }
    XCTAssertNotEqual(response.result, .invalidated)
  }
}
