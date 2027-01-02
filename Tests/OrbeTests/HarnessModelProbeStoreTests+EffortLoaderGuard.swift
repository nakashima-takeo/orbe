import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelProbeStoreTests {
  func testEffortLoaderProceedsWhenAgyShellPATHOrInstallGenerationSettlesBeforeTaskStarts() throws {
    try assertEffortLoaderProceedsAfterAgyShellPATHSettles()
    try assertEffortLoaderProceedsAfterInstallGenerationAdvances()
    try assertEffortLoaderStopsOnCommandConfigurationChange()
  }

  private func assertEffortLoaderProceedsAfterAgyShellPATHSettles() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let ws = UUID()
    let settled = AgySubcommandResolution.command(
      .init(executable: "/settled/agy", arguments: ["models"], environment: [:]))
    var isSettled = false
    runtime.modelProbeStore.probeSourceProvider = { [weak runtime] kind, command, workspaceId in
      guard let runtime else { return nil }
      return HarnessProbeSource(
        kind: kind, workspaceId: workspaceId, customAdapterCommand: command,
        agyModels: isSettled ? settled : .failed(.adapterNotInstalled(.agy)),
        globalGeneration: runtime.adapterConfiguration.globalGeneration(for: kind),
        workspaceGeneration: runtime.adapterConfiguration.workspaceGeneration(
          for: kind, workspaceId: workspaceId))
    }
    let offered = HarnessModelChoice(
      configId: "model", currentValue: "gemini-pro",
      options: [.init(value: "gemini-pro", name: "Pro")])
    provider.outcomes.set([
      .agy: .fetched(
        choice: offered, origin: .cliModels,
        efforts: [
          "gemini-pro": .init(
            options: [.init(value: "low", detail: nil), .init(value: "high", detail: nil)],
            recommended: "high", isFetched: true)
        ])
    ])
    let source = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
      folder: { TestScratch.caseDir.path },
      probeSource: { runtime.modelProbeStore.probeSourceProvider($0, nil, ws) })

    var fetched: HarnessEffortCandidates?
    let loader = HarnessEffortLoader(
      kind: .agy, model: "gemini-pro", source: source, needsCLISetting: false,
      localization: LocalizationStore(language: .ja))
    loader.onFetched = { _, candidates in fetched = candidates }
    isSettled = true

    pumpMain(until: { loader.fetch == .finished && fetched != nil })
    XCTAssertEqual(provider.calls.get().count, 1)
    XCTAssertEqual(fetched?.options.map(\.value), ["low", "high"])
  }

  private func assertEffortLoaderProceedsAfterInstallGenerationAdvances() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let ws = UUID()
    let offered = HarnessModelChoice(
      configId: "model", currentValue: "gpt-5", options: [.init(value: "gpt-5", name: "GPT-5")])
    provider.outcomes.set([
      .codex: .fetched(
        choice: offered, origin: .acp,
        efforts: [
          "gpt-5": .init(
            options: [.init(value: "medium", detail: nil), .init(value: "high", detail: nil)],
            recommended: "high", isFetched: true)
        ])
    ])
    provider.calls.set([])
    let source = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
      folder: { TestScratch.caseDir.path },
      probeSource: { runtime.probeSource(for: $0, workspaceId: ws, customAdapterCommand: nil) })

    var fetchedTarget: HarnessProbeSource?
    var fetched: HarnessEffortCandidates?
    let loader = HarnessEffortLoader(
      kind: .codex, model: "gpt-5", source: source, needsCLISetting: false,
      localization: LocalizationStore(language: .ja))
    loader.onFetched = { target, candidates in
      fetchedTarget = target
      fetched = candidates
    }
    runtime.invalidateAdapterConfiguration(for: .codex, scope: .installation)

    pumpMain(until: { loader.fetch == .finished && fetched != nil })
    XCTAssertEqual(provider.calls.get().count, 1)
    XCTAssertEqual(fetchedTarget?.installationGeneration, 1)
    XCTAssertEqual(fetched?.options.map(\.value), ["medium", "high"])
  }

  private func assertEffortLoaderStopsOnCommandConfigurationChange() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let ws = UUID()
    var currentCommand: String? = "cmd-a"
    provider.calls.set([])
    let source = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore,
      folder: { TestScratch.caseDir.path },
      probeSource: {
        runtime.probeSource(for: $0, workspaceId: ws, customAdapterCommand: currentCommand)
      })
    let loader = HarnessEffortLoader(
      kind: .codex, model: "gpt-5", source: source, needsCLISetting: false,
      localization: LocalizationStore(language: .ja))
    currentCommand = "cmd-b"
    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(ws, affectsFront: false, commands: .matching("cmd-a")))

    pumpMain(until: { loader.fetch == .finished })
    XCTAssertTrue(provider.calls.get().isEmpty)
  }

  func testPiggybackProbeFailureAttachesStatusToSurvivingWorkspace() throws {
    let runtime = openRuntime()
    defer { runtime.finalizeForTermination() }
    let store = runtime.modelProbeStore
    let (wsA, wsB) = (UUID(), UUID())
    let cmd = "shared-codex-fail"
    let gate = AsyncGate()
    defer { gate.release() }
    provider.gates.set([gate])
    provider.outcomes.set([.codex: .failed("probe failed")])

    let sourceA = runtime.probeSource(for: .codex, workspaceId: wsA, customAdapterCommand: cmd)
    let sourceB = runtime.probeSource(for: .codex, workspaceId: wsB, customAdapterCommand: cmd)
    let taskA = Task { @MainActor in await store.fetchModels(from: sourceA, condition: .always) }
    let taskB = Task { @MainActor in await store.fetchModels(from: sourceB, condition: .always) }
    pumpMain(until: { gate.hasEntered })

    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(wsA, affectsFront: false, commands: .matching(cmd)))
    gate.release()
    _ = try HarnessEngineTestSupport.awaitMain { await taskA.value }
    let responseB = try HarnessEngineTestSupport.awaitMain { await taskB.value }
    XCTAssertEqual(responseB.result, .failed("probe failed"))
    XCTAssertEqual(store.status(for: sourceB), .failed("probe failed"))

    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(wsA, affectsFront: false, commands: .matching(cmd)))
    XCTAssertEqual(store.status(for: sourceB), .failed("probe failed"))

    runtime.invalidateAdapterConfiguration(
      for: .codex, scope: .workspace(wsB, affectsFront: false, commands: .matching(cmd)))
    XCTAssertEqual(store.status(for: sourceB), .idle)
  }
}
