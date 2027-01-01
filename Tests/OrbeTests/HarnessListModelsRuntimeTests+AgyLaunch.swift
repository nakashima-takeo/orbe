import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessListModelsRuntimeTests {
  private typealias Support = HarnessEngineTestSupport

  func testAgentAndJobUseTheCallersModelSetAndValidateItsSourceBeforeLaunch() throws {
    let workspace = UUID()
    let provider = StubHarnessModelProbeProvider()
    let runtime = makeRuntime(
      workspaceId: workspace, models: provider, usage: StubHarnessUsageProvider())
    defer { runtime.finalizeForTermination() }
    let source = runtime.probeSource(for: .agy, workspaceId: workspace)
    let other = runtime.probeSource(for: .agy, workspaceId: UUID())
    provider.outcomes.set([.agy: models("gemini-x", effort: "low")])
    let response = try Support.awaitMain {
      await runtime.probeModels(from: source, condition: .always)
    }
    provider.outcomes.set([.agy: models("gemini-y", effort: "max")])
    Support.awaitMainVoid { _ = await runtime.probeModels(from: other, condition: .always) }
    let options = HarnessModelCatalog.resolveOptions(for: .agy, hubRegistry: runtime.hubRegistry)
    XCTAssertEqual(options.options.map(\.value), ["gemini-y"])
    let confirmed = response.launchResult(
      for: runtime.probeSource(for: .agy, workspaceId: workspace))
    assertLaunches(options: options, result: confirmed, effort: "low")
    assertRefusedEffort(options: options, result: confirmed)
    runtime.effectiveSettingsForWorkspace = { _ in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = "b acp"
      return EffectiveSettings(settings)
    }
    let changed = response.launchResult(
      for: runtime.probeSource(for: .agy, workspaceId: workspace))
    XCTAssertEqual(changed, .invalidated)
    let current = HarnessModelCatalogResolvedOptions(
      source: .live,
      choice: .init(
        configId: "model", currentValue: "gemini-x",
        options: [.init(value: "gemini-x", name: "X")]))
    assertCurrentEffortRequired(options: current, result: changed)
    runtime.effectiveSettingsForWorkspace = { _ in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = "a acp"
      return EffectiveSettings(settings)
    }
    runtime.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(workspace, affectsFront: false))
    let invalidated = response.launchResult(
      for: runtime.probeSource(for: .agy, workspaceId: workspace))
    XCTAssertEqual(invalidated, .failed(HarnessMessages.modelProbeCancelled))
    assertLaunches(options: current, result: invalidated, effort: "max")
    let known = HarnessEffortCandidates(
      options: [.init(value: "low", detail: nil)], recommended: nil, isFetched: true)
    assertLaunches(options: current, result: invalidated, effort: "max", candidates: known)
  }

  func testInvalidatedInitialModelFetchWithoutEffortCannotAuthorizeLaunch() throws {
    let workspace = UUID()
    let provider = StubHarnessModelProbeProvider()
    let runtime = makeRuntime(
      workspaceId: workspace, models: provider, usage: StubHarnessUsageProvider())
    let gate = AsyncGate()
    defer {
      gate.release()
      runtime.finalizeForTermination()
    }
    provider.gates.set([gate])
    provider.outcomes.set([.agy: models("gemini-x", effort: "low")])
    let source = runtime.probeSource(for: .agy, workspaceId: workspace)
    let task = Task { @MainActor in
      await runtime.probeModels(from: source, condition: .modelsMissing)
    }
    pumpMain(until: { gate.hasEntered })
    runtime.invalidateAdapterConfiguration(
      for: .agy, scope: .workspace(workspace, affectsFront: false))
    gate.release()
    let response = try Support.awaitMain { await task.value }
    let result = response.launchResult(
      for: runtime.probeSource(for: .agy, workspaceId: workspace))
    XCTAssertEqual(result, .failed(HarnessMessages.modelProbeCancelled))
    let options = HarnessModelCatalog.resolveOptions(for: .agy, hubRegistry: runtime.hubRegistry)
    XCTAssertEqual(options, .empty)
    let (agent, job) = resolveLaunches(options: options, result: result, effort: nil)
    XCTAssertEqual(agent, .explicitModelOptionsUnavailable(kind: .agy, requested: "gemini-x"))
    XCTAssertEqual(job, .explicitModelOptionsUnavailable(kind: .agy, requested: "gemini-x"))
  }

  private func resolveLaunches(
    options: HarnessModelCatalogResolvedOptions, result: HarnessModelProbeResult, effort: String?,
    candidates: HarnessEffortCandidates? = nil
  ) -> (HarnessAgentLaunchResolution, HarnessJobLaunchResolution) {
    let policy = HarnessFallbackFixtures.policy(sources: [
      .agy: .custom(command: "a acp", answersModelProbe: true)
    ])
    let agent = HarnessFallbackResolver.resolveAgentLaunch(
      .init(
        explicitKind: .agy, explicitModel: "gemini-x", explicitEffort: effort, globalChain: [],
        callerKind: .claude, callerModel: nil, lastManualModel: nil, policy: policy),
      modelOptions: { _ in options }, effortCandidates: { _, _ in candidates }, probe: result)
    let job = HarnessFallbackResolver.resolveJobLaunch(
      .init(
        explicitKind: .agy, explicitModel: "gemini-x", explicitEffort: effort, globalChain: [],
        fallbackKind: .agy, fallbackModel: nil, lastManualModel: nil, policy: policy),
      modelOptions: { _ in options }, effortCandidates: { _, _ in candidates }, probe: result)
    return (agent, job)
  }

  private func assertCurrentEffortRequired(
    options: HarnessModelCatalogResolvedOptions, result: HarnessModelProbeResult
  ) {
    let (agent, job) = resolveLaunches(options: options, result: result, effort: "max")
    XCTAssertEqual(agent, .needsModelProbe(kind: .agy, condition: .always))
    XCTAssertEqual(job, .needsModelProbe(kind: .agy, condition: .always))
    let known = HarnessEffortCandidates(
      options: [.init(value: "low", detail: nil)],
      recommended: nil, isFetched: true)
    let (child, step) = resolveLaunches(
      options: options, result: result, effort: "max", candidates: known)
    XCTAssertEqual(child, .needsModelProbe(kind: .agy, condition: .always))
    XCTAssertEqual(step, .needsModelProbe(kind: .agy, condition: .always))
  }

  private func assertLaunches(
    options: HarnessModelCatalogResolvedOptions, result: HarnessModelProbeResult, effort: String,
    candidates: HarnessEffortCandidates? = nil
  ) {
    let (agent, job) = resolveLaunches(
      options: options, result: result, effort: effort, candidates: candidates)
    guard case .launch(let child) = agent, case .launch(let step) = job else {
      return XCTFail("指定モデルの起動拒否 \(agent) \(job)")
    }
    XCTAssertEqual(child.model, "gemini-x")
    XCTAssertEqual(step.model, "gemini-x")
    XCTAssertEqual(child.effort?.effort, effort)
    XCTAssertEqual(step.effort?.effort, effort)
  }

  private func assertRefusedEffort(
    options: HarnessModelCatalogResolvedOptions, result: HarnessModelProbeResult
  ) {
    let (agent, job) = resolveLaunches(options: options, result: result, effort: "max")
    let unavailable = HarnessUnavailableEffort(
      kind: .agy, model: "gemini-x", effort: "max", selectable: ["low"])
    XCTAssertEqual(agent, .explicitEffortUnavailable(unavailable))
    XCTAssertEqual(job, .explicitEffortUnavailable(unavailable))
  }
}
