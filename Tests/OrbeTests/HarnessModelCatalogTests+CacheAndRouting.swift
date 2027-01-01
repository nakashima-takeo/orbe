import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelCatalogTests {
  func testConversationCacheRetentionExpirationAndClaudeHintsNotification() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let registry = runtime.hubRegistry
    defer { runtime.finalizeForTermination() }
    let workspace = UUID()
    let codexA = HarnessProbeSource(kind: .codex, customAdapterCommand: "a")
    let codexB = HarnessProbeSource(kind: .codex, customAdapterCommand: "b")
    let choiceA = HarnessModelChoice(
      configId: "model", currentValue: "m-a",
      options: [HarnessACPSelectOption(value: "m-a", name: "A")])
    let choiceB = HarnessModelChoice(
      configId: "model", currentValue: "m-b",
      options: [HarnessACPSelectOption(value: "m-b", name: "B")])
    registry.recordSessionModelChoice(choiceA, from: codexA)
    registry.recordSessionModelChoice(choiceB, from: codexB)
    XCTAssertEqual(registry.cachedModelChoice(for: .codex, validFor: codexA), choiceA)
    XCTAssertEqual(registry.cachedModelChoice(for: .codex, validFor: codexB), choiceB)

    var notifications = 0
    registry.onQuotaModelHintsChanged = { kind, _ in
      if kind == .claude { notifications += 1 }
    }
    let managedSource = runtime.probeSource(for: .claude, workspaceId: workspace)
    let customSource = HarnessProbeSource(kind: .claude, customAdapterCommand: "custom-claude")
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [HarnessACPSelectOption(value: "default", name: "Default", description: "Opus 4.6")])
    registry.recordSessionModelChoice(opus, from: managedSource)
    registry.recordSessionModelChoice(opus, from: customSource)
    let beforeInstall = notifications

    runtime.invalidateAdapterConfiguration(for: .claude, scope: .installation)
    XCTAssertNil(
      registry.cachedModelChoice(
        for: .claude, validFor: runtime.probeSource(for: .claude, workspaceId: workspace)))
    XCTAssertEqual(registry.cachedModelChoice(for: .claude, validFor: customSource), opus)
    XCTAssertEqual(notifications, beforeInstall + 1)

    let probeChoice = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [HarnessACPSelectOption(value: "default", name: "Default", description: "Opus 4.6")])
    let ws1 = UUID()
    let ws2 = UUID()
    let probeSource = runtime.probeSource(for: .claude, workspaceId: ws1)
    XCTAssertEqual(
      registry.commitModelCache(
        kind: .claude, choice: probeChoice, origin: .acp, source: probeSource),
      .saved)
    let afterCommit = notifications
    runtime.invalidateAdapterConfiguration(for: .claude, scope: .all)
    XCTAssertNil(registry.cachedModelChoice(for: .claude, validFor: customSource))
    XCTAssertNil(
      registry.cachedModelChoice(
        for: .claude, validFor: runtime.probeSource(for: .claude, workspaceId: ws2)))
    XCTAssertEqual(notifications, afterCommit + 1)
  }

  func testHubIdsForAgyTargetIncludesConnectedOutdatedSessionAndExcludesDifferentExecutable() throws
  {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let root = TestScratch.caseDir
    let oldBin = root.appendingPathComponent("old")
    let newBin = root.appendingPathComponent("new")
    let script = "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy \"$@\"\n"
    _ = try HarnessAdapterTestSupport.makeExecutable(in: oldBin, name: "agy", body: script)
    _ = try HarnessAdapterTestSupport.makeExecutable(in: newBin, name: "agy", body: script)

    let resolver = HarnessAdapterResolver(adaptersFolder: { nil })
    let oldAdapter = try resolver.resolveCommand(
      for: .agy, customCommand: "agy acp", path: oldBin.path)
    let newAdapter = try resolver.resolveCommand(
      for: .agy, customCommand: "agy acp", path: newBin.path)
    let wsOld = UUID()
    let wsNew = UUID()
    let oldHub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: wsOld, kind: .agy, launcher: { _ in oldAdapter }))
    }
    let newHub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: wsNew, kind: .agy, launcher: { _ in newAdapter }))
    }
    let ids = runtime.hubRegistry.hubIds(forAgyTarget: .resolved(oldAdapter.target)) { _, _ in
      .resolved(newAdapter.target)
    }
    XCTAssertEqual(ids, [ObjectIdentifier(oldHub)])
    XCTAssertFalse(ids.contains(ObjectIdentifier(newHub)))
  }
}
