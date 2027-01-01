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
    ("persistent", "Keep working on long-running tasks"),
  ].map { HarnessEffortOption(value: $0.0, detail: $0.1) }

  let configStore: HarnessConfigStore
  let catalog: HarnessEffortCatalog
  let provider = StubHarnessModelProbeProvider()
  let probeStore: HarnessModelProbeStore
  let usageStore = DesignSceneFixtures.harnessPreviewUsageStore()
  let stream: HarnessStreamModel
  let modelCatalog: HarnessModelCatalogSnapshot
  var state = HarnessModelTargetState(
    currentKind: .claude, currentModel: "opus", modelSwitchBlocker: nil,
    parentHandoffBlocker: nil)

  init(
    isConfigAvailable: Bool = true,
    conversationStore: HarnessConversationStore? = nil,
    claudeModels: [String] = ["opus", "fable", "sonnet", "claude-haiku-4-5-20251001"]
  ) throws {
    catalog = HarnessEffortCatalog(store: conversationStore)
    configStore =
      isConfigAvailable
      ? HarnessConfigStore.open(
        folder: TestScratch.caseDir.appendingPathComponent(UUID().uuidString, isDirectory: true))
      : HarnessConfigStore(opening: .refused("read only"))
    stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), usageStore: usageStore,
      actions: .none, localization: LocalizationStore(language: .ja))
    probeStore = HarnessModelProbeStore(provider: provider)
    probeStore.effortCatalog = catalog
    probeStore.canLaunchCLI = { _ in true }
    modelCatalog = HarnessModelCatalogSnapshot(
      entries: [
        (HarnessAgentKind.claude, claudeModels),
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
    stream.efforts = efforts
    report(model: "opus", effort: "high")
  }

  var efforts: HarnessDefaultEffortSource {
    HarnessDefaultEffortSource(
      configStore: configStore, probeStore: probeStore,
      folder: { "/Users/demo/github/orbe" },
      probeSource: { [probeStore] in probeStore.probeSourceProvider($0, nil, nil) })
  }

  func report(
    kind: HarnessAgentKind = .claude, model: String, effort: String?, pending: String? = nil,
    hasRunningTurn: Bool = false, isModelSwitching: Bool = false
  ) {
    var source = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe",
      sessions: [
        HarnessStreamSessionSummary(
          id: "s1", seq: 1, kind: kind, parentId: nil, agent: nil, agentSource: nil, model: model,
          effort: effort, state: hasRunningTurn ? .working : .idle)
      ],
      entriesBySession: [
        "s1": [
          .delivered(items: [
            HarnessDeliveredItem(
              kind: .human, summary: "復元の競合を直してください", shown: "復元の競合を直してください")
          ]),
          .message(text: "スクロール位置の保存を 1 か所にまとめ、復元との競合を解消しました。"),
          .outcome(
            .completed(
              waits: [], reportedTo: nil, held: false,
              meta: HarnessTurnMeta(kind: kind, model: model, effort: effort, durationMs: 48_300))),
        ]
      ],
      pendingBySession: [:], activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    source.isLiveOverride = true
    source.hasRunningTurn = hasRunningTurn
    source.isModelSwitching = isModelSwitching
    source.pendingEffort = pending
    source.previewNow = DesignSceneFixtures.designOpenedAt
    source.previewTurnStartedAt = DesignSceneFixtures.harnessPreviewTurnStartedAt
    source.workingLocation = DesignSceneFixtures.harnessWorkingLocation()
    stream.previewSource = source
    stream.reloadAll()
  }

  func makeConversationPalette(
    blocker: @escaping @autoclosure () -> HarnessEffortChangeBlocker? = nil,
    applyEffort: HarnessTargetApply<String, HarnessSetEffortResult> = .sync { _ in .changed }
  ) -> HarnessEffortPaletteModel {
    HarnessEffortPaletteModel(
      workspaceId: UUID(), tabId: 1,
      target: HarnessEffortPaletteTarget(
        readState: { [stream, catalog] in
          guard let root = stream.rootSummary, let model = root.model else { return nil }
          let candidates = catalog.candidates(for: root.kind, model: model)
          return HarnessEffortTargetState(
            kind: root.kind, model: model, current: root.effort, options: candidates?.options,
            recommended: candidates?.recommended, blocker: blocker())
        },
        applyEffort: applyEffort, efforts: efforts),
      localization: LocalizationStore(language: .ja))!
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
      ], for: .claude, startedAt: .now)
    catalog.recordFetched(
      [
        "gpt-6.3-astra": HarnessEffortCandidates(
          options: Self.codexEfforts, recommended: "medium")
      ], for: .codex, startedAt: .now)
  }
}
