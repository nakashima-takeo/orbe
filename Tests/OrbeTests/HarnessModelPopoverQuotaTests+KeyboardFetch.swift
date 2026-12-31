import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelPopoverQuotaTests {
  func testFetchModelsFromKeyboardResolvesTargetsInThreeStages() throws {
    try verifyStage1SelectedSectionAndFetchingNoOp()
    try verifyStage2UncachedPriorityAndFilterVisibility()
    try verifyStage3RefetchFallbackMisoperationPreventionAndSubmittingGuard()
  }

  private func verifyStage1SelectedSectionAndFetchingNoOp() throws {
    let provider = StubHarnessModelProbeProvider()
    let store = HarnessModelProbeStore(provider: provider)
    let codexGate = AsyncGate()
    provider.gates.set([codexGate])
    let agyChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini")])
    store.cachedModelChoice = { $0.kind == .agy ? agyChoice : nil }

    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.claude, .codex, .agy]),
      resolvedOptions: [
        .claude: .empty,
        .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, choice: agyChoice),
      ],
      currentRootKind: nil)
    let palette = makeKeyboardFetchPalette(catalog: catalog, store: store)

    palette.modality = .pointer
    palette.hover("codex/default")
    XCTAssertEqual(palette.selectedId, "codex/default")
    XCTAssertEqual(palette.fetchModelsFromKeyboard(), [.codex])
    pumpMain(until: { store.status(for: .codex) == .fetching })
    palette.sync()
    XCTAssertEqual(palette.fetchModelsFromKeyboard(), [], "選択中セクションが取得中なら他 CLI へ落ちない")

    codexGate.release()
    pumpMain(until: { store.status(for: .codex) != .fetching })
    palette.sync()

    provider.calls.set([])
    palette.modality = .pointer
    palette.hover("agy/option/gemini-3-pro")
    XCTAssertEqual(palette.selectedId, "agy/option/gemini-3-pro")
    XCTAssertEqual(palette.fetchModelsFromKeyboard(), [.agy])
    pumpMain(until: { provider.calls.get().map(\.kind) == [.agy] })
    XCTAssertEqual(provider.calls.get().map(\.kind), [.agy], "キャッシュ済み agy でも force: true で再取得する")
  }

  private func verifyStage2UncachedPriorityAndFilterVisibility() throws {
    let provider = StubHarnessModelProbeProvider()
    let store = HarnessModelProbeStore(provider: provider)
    let codexGate = AsyncGate()
    provider.gates.set([codexGate])
    let agyChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini")])
    store.cachedModelChoice = { $0.kind == .agy ? agyChoice : nil }

    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.claude, .codex, .agy]),
      resolvedOptions: [
        .claude: DesignSceneFixtures.harnessCatalogOptions(["claude-opus-4-7"]),
        .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, choice: agyChoice),
      ],
      currentRootKind: .claude)
    let palette = makeKeyboardFetchPalette(catalog: catalog, store: store, currentKind: .claude)

    XCTAssertEqual(palette.selectedId, "claude/option/claude-opus-4-7")
    palette.query = "claude"
    XCTAssertEqual(palette.fetchModelsFromKeyboard(), [], "絞り込みで非表示の未取得 CLI は取得しない")

    palette.query = ""
    XCTAssertEqual(palette.fetchModelsFromKeyboard(), [.codex])
    pumpMain(until: {
      store.status(for: .codex) == .fetching && provider.calls.get().map(\.kind) == [.codex]
    })
    palette.sync()
    XCTAssertEqual(
      palette.fetchModelsFromKeyboard(), [], "表示中の .fetch がすべて取得中なら .refetch へ落ちない")
    XCTAssertEqual(provider.calls.get().map(\.kind), [.codex])

    codexGate.release()
    pumpMain(until: { store.status(for: .codex) != .fetching })
  }

  private func verifyStage3RefetchFallbackMisoperationPreventionAndSubmittingGuard() throws {
    let provider = StubHarnessModelProbeProvider()
    let store = HarnessModelProbeStore(provider: provider)
    let codexChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [HarnessACPSelectOption(value: "gpt-5.4", name: "GPT")])
    let agyChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini")])
    store.cachedModelChoice = { source in
      switch source.kind {
      case .codex: codexChoice
      case .agy: agyChoice
      case .claude: nil
      }
    }

    let withSetupCatalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.claude, .agy]),
      resolvedOptions: [
        .claude: DesignSceneFixtures.harnessCatalogOptions(["claude-opus-4-7"]),
        .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, choice: agyChoice),
      ],
      currentRootKind: .claude)
    let setupPalette = makeKeyboardFetchPalette(
      catalog: withSetupCatalog, store: store, currentKind: .claude)
    XCTAssertEqual(setupPalette.fetchModelsFromKeyboard(), [], "ライブ親選択中は .refetch へ誤爆しない")
    setupPalette.modality = .pointer
    setupPalette.hover("codex/setup")
    XCTAssertEqual(setupPalette.selectedId, "codex/setup")
    XCTAssertEqual(setupPalette.fetchModelsFromKeyboard(), [], "未導入行選択中は .refetch へ誤爆しない")

    let allCachedCatalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.claude, .codex, .agy]),
      resolvedOptions: [
        .claude: DesignSceneFixtures.harnessCatalogOptions(["claude-opus-4-7"]),
        .codex: HarnessModelCatalogResolvedOptions(source: .cached, choice: codexChoice),
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, choice: agyChoice),
      ],
      currentRootKind: .claude)
    let blockedPalette = makeKeyboardFetchPalette(
      catalog: allCachedCatalog, store: store, currentKind: .claude,
      modelSwitchBlocker: .turnActive)
    XCTAssertNil(blockedPalette.selectedId)
    let codexGate = AsyncGate()
    let agyGate = AsyncGate()
    provider.gates.set([codexGate, agyGate])
    XCTAssertEqual(blockedPalette.fetchModelsFromKeyboard(), [.codex, .agy])
    pumpMain(until: { provider.calls.get().count == 2 })
    XCTAssertEqual(Set(provider.calls.get().map(\.kind)), [.codex, .agy])
    codexGate.release()
    agyGate.release()
    pumpMain(until: {
      store.status(for: .codex) != .fetching && store.status(for: .agy) != .fetching
    })

    verifySubmittingGuard(catalog: allCachedCatalog, store: store)
  }

  private func verifySubmittingGuard(
    catalog: HarnessModelCatalogSnapshot, store: HarnessModelProbeStore
  ) {
    let submitGate = AsyncGate()
    let submittingPalette = makeKeyboardFetchPalette(
      catalog: catalog, store: store, currentKind: .claude,
      applySelection: .async { _ in
        _ = await submitGate.wait()
        return .switched(kind: .codex, model: "gpt-5.4")
      })
    submittingPalette.tap("codex/option/gpt-5.4")
    XCTAssertTrue(submittingPalette.isSubmitting)
    XCTAssertEqual(submittingPalette.fetchModelsFromKeyboard(), [], "切替送信中は取得を起動しない")
    submitGate.release()
  }

  private func makeKeyboardFetchPalette(
    catalog: HarnessModelCatalogSnapshot,
    store: HarnessModelProbeStore,
    currentKind: HarnessAgentKind? = nil,
    modelSwitchBlocker: HarnessModelSwitchBlocker? = nil,
    applySelection: HarnessTargetApply<HarnessModelTargetSelection, HarnessModelTargetResult> =
      .sync { .switched(kind: $0.kind, model: nil) }
  ) -> HarnessModelPaletteModel {
    let state = HarnessModelTargetState(
      currentKind: currentKind,
      currentModel: currentKind == .claude ? "claude-opus-4-7" : nil,
      modelSwitchBlocker: modelSwitchBlocker,
      parentHandoffBlocker: nil)
    let target = HarnessModelPaletteTarget(
      readState: { state },
      initialCatalog: catalog,
      refreshCatalog: { catalog },
      applySelection: applySelection,
      openAdapterSettings: { _ in },
      usageStore: nil,
      modelProbeStore: store,
      previewNow: DesignSceneFixtures.designOpenedAt,
      isDraft: currentKind == nil)
    return HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1, target: target,
      localization: LocalizationStore(language: .ja))!
  }
}
