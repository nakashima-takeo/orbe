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

  func testClaudeHintsNotificationOnProbeOnlyCacheExpiration() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer { runtime.finalizeForTermination() }
    var notifications = 0
    runtime.hubRegistry.onQuotaModelHintsChanged = { kind, _ in
      if kind == .claude { notifications += 1 }
    }
    let probeChoice = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [HarnessACPSelectOption(value: "default", name: "Default", description: "Opus 4.6")])
    let ws1 = UUID()
    let ws2 = UUID()
    let onlySource = runtime.probeSource(for: .claude, workspaceId: ws1)
    XCTAssertEqual(
      runtime.hubRegistry.commitModelCache(
        kind: .claude, choice: probeChoice, origin: .acp, source: onlySource),
      .saved)
    let beforeExpire = notifications
    runtime.invalidateAdapterConfiguration(for: .claude, scope: .all)
    XCTAssertNil(
      runtime.hubRegistry.cachedModelChoice(
        for: .claude, validFor: runtime.probeSource(for: .claude, workspaceId: ws2)))
    XCTAssertEqual(notifications, beforeExpire + 1)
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

  func testManagedInstallationUpdateIsolatesRunningOldGenerationSessionFromNewProbe() throws {
    let provider = StubHarnessModelProbeProvider()
    HarnessModelProbeProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let hub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: workspace, kind: .codex,
          launcher: HarnessEngineTestSupport.fakeLauncher()))
    }
    XCTAssertEqual(hub.rootSession.connection?.probeSource.installationGeneration, 0)

    runtime.invalidateAdapterConfiguration(for: .codex, scope: .installation)
    let nextSource = runtime.probeSource(for: .codex, workspaceId: workspace)
    XCTAssertEqual(nextSource.installationGeneration, 1)
    XCTAssertNil(runtime.hubRegistry.liveModelChoice(for: .codex, validFor: nextSource))

    let nextChoice = HarnessModelChoice(
      configId: "model", currentValue: "gpt-next",
      options: [HarnessACPSelectOption(value: "gpt-next", name: "Next")])
    provider.outcomes.set([.codex: .fetched(choice: nextChoice, origin: .acp)])
    let response = try HarnessEngineTestSupport.awaitMain {
      await runtime.modelProbeStore.fetchModels(from: nextSource, condition: .modelsMissing)
    }
    XCTAssertEqual(response.result, .fetched(nextChoice, origin: .acp))
    XCTAssertEqual(
      runtime.hubRegistry.cachedModelChoice(for: .codex, validFor: nextSource), nextChoice)
  }

  func testGlobalCommandChangeDoesNotAdvanceInstallationGenerationForRunningManagedSession() throws
  {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let claudeHub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: workspace, kind: .claude,
          launcher: HarnessEngineTestSupport.fakeLauncher()))
    }
    let codexHub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: workspace, kind: .codex,
          launcher: HarnessEngineTestSupport.fakeLauncher()))
    }
    XCTAssertEqual(claudeHub.rootSession.connection?.probeSource.installationGeneration, 0)
    XCTAssertEqual(codexHub.rootSession.connection?.probeSource.installationGeneration, 0)

    runtime.invalidateAdapterConfiguration(for: .claude, scope: .all)
    runtime.invalidateAdapterConfiguration(for: .codex, scope: .all)

    XCTAssertEqual(runtime.adapterConfiguration.globalGeneration(for: .claude), 1)
    XCTAssertEqual(runtime.adapterConfiguration.globalGeneration(for: .codex), 1)
    XCTAssertEqual(runtime.adapterConfiguration.installationGeneration(for: .claude), 0)
    XCTAssertEqual(runtime.adapterConfiguration.installationGeneration(for: .codex), 0)
    let claudeSource = runtime.probeSource(
      for: .claude, workspaceId: workspace, customAdapterCommand: nil)
    let codexSource = runtime.probeSource(
      for: .codex, workspaceId: workspace, customAdapterCommand: nil)
    XCTAssertEqual(claudeSource.installationGeneration, 0)
    XCTAssertEqual(codexSource.installationGeneration, 0)
    XCTAssertTrue(claudeHub.rootSession.matchesModelSource(claudeSource))
    XCTAssertTrue(codexHub.rootSession.matchesModelSource(codexSource))
    XCTAssertFalse(
      claudeHub.rootSession.matchesModelSource(claudeSource, requiresValidCache: true))
    XCTAssertEqual(
      HarnessModelCatalog.resolveOptions(
        for: .claude, hubRegistry: runtime.hubRegistry, currentHub: claudeHub, source: nil
      ).source, .live)
    XCTAssertEqual(
      HarnessModelCatalog.resolveOptions(
        for: .claude, hubRegistry: runtime.hubRegistry, currentHub: claudeHub, source: claudeSource
      ).source, .none)
    XCTAssertNil(runtime.hubRegistry.liveModelChoice(for: .claude, validFor: claudeSource))
    XCTAssertNil(runtime.hubRegistry.liveModelChoice(for: .codex, validFor: codexSource))

    runtime.invalidateAdapterConfiguration(for: .claude, scope: .installation)
    XCTAssertEqual(runtime.adapterConfiguration.globalGeneration(for: .claude), 1)
    XCTAssertEqual(runtime.adapterConfiguration.installationGeneration(for: .claude), 1)
    XCTAssertFalse(
      claudeHub.rootSession.matchesModelSource(
        runtime.probeSource(for: .claude, workspaceId: workspace, customAdapterCommand: nil)))
  }

  func testClosingRunningClaudeSessionAfterCacheClearEmitsQuotaModelHintsChange() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let cmdA = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    let cmdB = "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude --add-model extra"
    func openCustom(_ command: String, description: String) throws -> HarnessHub {
      let adapter = HarnessAdapterCommand(
        executable: HarnessTestSupport.fakeACPPath,
        arguments: [
          "--cli-style", "claude", "--add-model", "default",
          "--default-model-description", description,
        ],
        customAdapterCommand: command)
      return try HarnessEngineTestSupport.awaitMain {
        try await runtime.hubRegistry.openNew(
          HarnessEngineTestSupport.makeOptions(kind: .claude, launcher: { _ in adapter }))
      }
    }
    let hubA = try openCustom(cmdA, description: "Opus 4.6")
    _ = try openCustom(cmdB, description: "Sonnet 4.6")
    runtime.hubRegistry.expireModelCache(for: .claude, scope: .all)

    var notifications = 0
    runtime.hubRegistry.onQuotaModelHintsChanged = { kind, _ in
      if kind == .claude { notifications += 1 }
    }
    HarnessEngineTestSupport.awaitMainVoid {
      await runtime.hubRegistry.beginShutdown(conversationId: hubA.conversationId)?.value
    }
    XCTAssertGreaterThanOrEqual(notifications, 1)
  }

  func testConnectedClaudeParentAppliesVerifiedModelChoiceAcrossOptionsAndAgentLaunch() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      HarnessEngineTestSupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let adapter = HarnessAdapterCommand(
      executable: HarnessTestSupport.fakeACPPath,
      arguments: [
        "--cli-style", "claude", "--add-model", "default",
        "--default-model-description", "Sonnet 4.6",
      ])
    let hub = try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: workspace, kind: .claude, launcher: { _ in adapter }))
    }
    let source = runtime.probeSource(for: .claude, workspaceId: workspace)
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [HarnessACPSelectOption(value: "default", name: "Default", description: "Opus 4.6")])
    hub.showRootExhaustedStopBanner(
      .init(candidates: [.init(kind: .claude, model: "default", reason: .poolReserved)]))
    hub.recordModelChoice(opus, from: source, isRecoveryVerification: true)

    let withSource = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: runtime.hubRegistry, currentHub: hub, source: source)
    XCTAssertEqual(withSource.source, .live)
    XCTAssertEqual(withSource.modelNames, hub.rootSession.currentModelChoice?.options.map(\.value))
    XCTAssertEqual(
      withSource.quotaHints, HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6"))

    let fromSnapshot = HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: runtime.hubRegistry, currentHub: hub, source: nil)
    XCTAssertEqual(
      fromSnapshot.quotaHints, HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6"))

    let agentOptions = HarnessModelCatalog.resolveAgentOptions(
      for: .claude, caller: hub.rootSession, hub: hub, hubRegistry: runtime.hubRegistry,
      source: source)
    XCTAssertEqual(
      agentOptions.quotaHints, HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6"))

    let opusExhausted = HarnessFallbackFixtures.quota(
      .claude, pools: [HarnessFallbackFixtures.pool("seven_day_opus", weekly: 100, resetsIn: 600)])
    let policy = HarnessFallbackFixtures.policy(quotas: [opusExhausted])
    let resolution = HarnessFallbackResolver.resolveAgentLaunch(
      HarnessAgentLaunchRequest(
        explicitKind: .claude, explicitModel: "default", explicitEffort: nil, globalChain: [],
        callerKind: .claude, callerModel: "default", lastManualModel: nil, policy: policy),
      modelOptions: { _ in agentOptions },
      effortCandidates: { _, _ in nil },
      probe: nil)
    guard case .allFallbackCandidatesUnavailable(let evaluations, true, nil) = resolution else {
      return XCTFail("verified Opus 枯渇により Agent(claude, default) は拒否されるべき: \(resolution)")
    }
    XCTAssertEqual(evaluations.first?.kind, .claude)
    XCTAssertTrue(evaluations.first?.isHardExhausted == true)
  }
}
