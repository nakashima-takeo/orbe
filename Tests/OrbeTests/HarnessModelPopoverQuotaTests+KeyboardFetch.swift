import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// モデルポップオーバー表示中の `⌘R`（`HarnessModelPaletteModel.fetchModelsFromKeyboard`）の
/// 3 段階対象解決——① 選択中セクション優先（取得中は no-op）、② 対象外／未選択時は表示中の `.fetch` のみ、
/// ③ `.fetch` 0 件時は未選択に限り表示中の `.refetch`（対象外行選択中は誤爆防止）、および送信中ガード——を守る。
///
/// 壊れると何が起きるか。選択中の CLI 以外まで一斉に外部プロセスが起動する、ライブ親や未導入行の選択中に
/// キャッシュ済み CLI へ強制再取得が誤爆する、切替不可ブロック中にキーボードから候補を取得・再取得できない。
extension HarnessModelPopoverQuotaTests {
  /// `fetchModelsFromKeyboard()` の 3 段階対象解決・`force` 切替・取得中／送信中ガードを本物の
  /// `HarnessModelProbeStore` 越しに検証する。
  func testFetchModelsFromKeyboardResolvesTargetsInThreeStages() throws {
    try verifyStage1SelectedSectionAndFetchingNoOp()
    try verifyStage2UncachedPriorityAndFilterVisibility()
    try verifyStage3RefetchFallbackMisoperationPreventionAndSubmittingGuard()
  }

  /// 第 1 段階: 選択中セクションが `.fetch` / `.refetch` ならその CLI のみ実行し、取得中なら他へ落ちず no-op。
  private func verifyStage1SelectedSectionAndFetchingNoOp() throws {
    let provider = StubHarnessModelProbeProvider()
    let store = HarnessModelProbeStore(provider: provider)
    let codexGate = AsyncGate()
    provider.gates.set([codexGate])
    let agyChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini")])
    store.cachedModelChoice = { $0 == .agy ? agyChoice : nil }

    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.claude, .codex, .agy]),
      resolvedOptions: [
        .claude: .empty,
        .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, choice: agyChoice),
      ],
      currentRootKind: nil)
    let palette = makeKeyboardFetchPalette(catalog: catalog, store: store)

    // 選択行を未取得 codex に置くと、同じく未取得の claude を巻き込まず codex のみ取得する。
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

    // 選択行をキャッシュ済み agy（.refetch）に置くと、force: true で agy のみ再取得がプロバイダへ到達する。
    provider.calls.set([])
    palette.modality = .pointer
    palette.hover("agy/option/gemini-3-pro")
    XCTAssertEqual(palette.selectedId, "agy/option/gemini-3-pro")
    XCTAssertEqual(palette.fetchModelsFromKeyboard(), [.agy])
    pumpMain(until: { provider.calls.get().map(\.kind) == [.agy] })
    XCTAssertEqual(provider.calls.get().map(\.kind), [.agy], "キャッシュ済み agy でも force: true で再取得する")
  }

  /// 第 2 段階: 選択行が対象外（ライブ親など）のときは表示中の `.fetch` のみ実行し、全取得中や非表示時は no-op。
  private func verifyStage2UncachedPriorityAndFilterVisibility() throws {
    let provider = StubHarnessModelProbeProvider()
    let store = HarnessModelProbeStore(provider: provider)
    let codexGate = AsyncGate()
    provider.gates.set([codexGate])
    let agyChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini")])
    store.cachedModelChoice = { $0 == .agy ? agyChoice : nil }

    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.claude, .codex, .agy]),
      resolvedOptions: [
        .claude: DesignSceneFixtures.harnessCatalogOptions(["claude-opus-4-7"]),
        .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, choice: agyChoice),
      ],
      currentRootKind: .claude)
    let palette = makeKeyboardFetchPalette(catalog: catalog, store: store, currentKind: .claude)

    // 初期選択はライブ親 claude（headerFetchAction == nil）。表示中の .fetch（codex）のみ実行し agy を実行しない。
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

  /// 第 3 段階: `.fetch` 0 件時は未選択時のみ表示中 `.refetch` を実行し、対象外行選択中や送信中は no-op。
  private func verifyStage3RefetchFallbackMisoperationPreventionAndSubmittingGuard() throws {
    let provider = StubHarnessModelProbeProvider()
    let store = HarnessModelProbeStore(provider: provider)
    let codexChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [HarnessACPSelectOption(value: "gpt-5.4", name: "GPT")])
    let agyChoice = HarnessModelChoice(
      configId: "model", currentValue: "",
      options: [HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini")])
    store.cachedModelChoice = { kind in
      switch kind {
      case .codex: codexChoice
      case .agy: agyChoice
      case .claude: nil
      }
    }

    // 1. 対象外行（ライブ親・未導入行）を選択中はキャッシュ済み CLI へ誤爆しない。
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

    // 2. Stage 1 全ブロック（selectedId == nil）時は表示中の .refetch && !isFetching を force: true で再取得する。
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
    applySelection: HarnessModelTargetApply = .sync { .switched(kind: $0.kind, model: nil) }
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
