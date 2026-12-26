import Foundation
import OrbeTestSupport

@testable import Orbe

@MainActor
final class HarnessEffortScene {
  static let claudeEfforts = ["low", "medium", "high", "xhigh", "max"].map {
    HarnessEffortOption(value: $0, detail: nil)
  }
  static let codexEfforts = [
    ("low", "Fast responses with lighter reasoning"),
    ("medium", "Balances speed and reasoning depth for everyday tasks"),
    ("high", "Greater reasoning depth for complex problems"),
    ("xhigh", "Extra high reasoning depth for complex problems"),
    ("max", "Maximum reasoning depth for the hardest problems"),
    ("ultra", "Maximum reasoning with automatic task delegation"),
    (
      "persistent",
      "Keep working on long-running tasks across many steps until the whole goal is finished"
    ),
  ].map { HarnessEffortOption(value: $0.0, detail: $0.1) }

  let configStore: HarnessConfigStore
  let catalog = HarnessEffortCatalog()
  let provider = StubHarnessModelProbeProvider()
  let probeStore: HarnessModelProbeStore
  let usageStore = DesignSceneFixtures.harnessPreviewUsageStore()
  let stream: HarnessStreamModel
  let modelCatalog: HarnessModelCatalogSnapshot
  var state = HarnessModelTargetState(
    currentKind: .claude, currentModel: "opus", modelSwitchBlocker: nil,
    parentHandoffBlocker: nil)

  init(isConfigAvailable: Bool = true) throws {
    configStore =
      isConfigAvailable
      ? HarnessConfigStore.open(
        folder: TestScratch.caseDir.appendingPathComponent(UUID().uuidString, isDirectory: true))
      : HarnessConfigStore(opening: .refused("read only"))
    stream = DesignSceneFixtures.harnessUsageStreamModel(usageStore: usageStore)
    probeStore = HarnessModelProbeStore(provider: provider)
    probeStore.effortCatalog = catalog
    probeStore.canLaunchCLI = { _ in true }
    modelCatalog = HarnessModelCatalogSnapshot(
      entries: [
        (HarnessAgentKind.claude, ["opus", "fable", "sonnet", "claude-haiku-4-5-20251001"]),
        (.codex, ["gpt-6.3-astra", "gpt-5.6-luna"]),
        (.agy, ["gemini-4-neon"]),
      ].map { kind, models in
        HarnessModelCatalogEntry(
          kind: kind,
          adapterStatus: DesignSceneFixtures.harnessAdapterStatus(kind, available: true),
          resolvedOptions: DesignSceneFixtures.harnessCatalogOptions(models),
          isCurrentRoot: kind == .claude)
      })
    provider.cliEfforts.set([
      "opus": "xhigh", "fable": "high", "sonnet": "default", "gpt-6.3-astra": "max",
    ])
    recordCandidates()
    if isConfigAvailable {
      for (kind, model, effort) in [
        (HarnessAgentKind.claude, "opus", "high"), (.claude, "sonnet", "medium"),
        (.codex, "gpt-6.3-astra", "ultra"),
      ] {
        try configStore.setDefaultEffort(effort, kind: kind, model: model)
      }
    }
  }

  var efforts: HarnessDefaultEffortSource {
    HarnessDefaultEffortSource(
      configStore: configStore, catalog: catalog, probeStore: probeStore,
      folder: "/Users/demo/github/orbe")
  }

  func makePalette() -> HarnessModelPaletteModel {
    HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1,
      target: HarnessModelPaletteTarget(
        readState: { self.state },
        initialCatalog: modelCatalog,
        refreshCatalog: { self.modelCatalog },
        applySelection: .async { .switched(kind: $0.kind, model: nil) },
        openAdapterSettings: { _ in },
        usageStore: usageStore,
        modelProbeStore: probeStore,
        previewNow: DesignSceneFixtures.designOpenedAt,
        isDraft: false,
        efforts: efforts),
      localization: LocalizationStore(language: .ja))!
  }

  private func recordCandidates() {
    catalog.recordFetched(
      [
        "opus": HarnessEffortCandidates(options: Self.claudeEfforts, recommended: "medium"),
        "sonnet": HarnessEffortCandidates(options: Self.claudeEfforts, recommended: "medium"),
        "claude-haiku-4-5-20251001": HarnessEffortCandidates(options: [], recommended: nil),
      ], for: .claude)
    catalog.recordFetched(
      [
        "gpt-6.3-astra": HarnessEffortCandidates(
          options: Self.codexEfforts, recommended: "medium")
      ], for: .codex)
  }
}
