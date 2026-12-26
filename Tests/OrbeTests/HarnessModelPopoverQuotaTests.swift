import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HarnessModelPopoverQuotaTests: PaletteCardWindowTestCase {
  func row(_ palette: HarnessModelPaletteModel, _ id: String) -> HarnessModelPopoverRow? {
    palette.content.rows.first { $0.id == id }
  }

  func section(
    _ content: HarnessModelPopoverContent, _ kind: HarnessAgentKind
  ) -> HarnessModelPopoverSection? {
    content.sections.first { $0.kind == kind }
  }

  func testUncachedCLIFetchHeaderActionFetchesAndListsCandidates() throws {
    let scene = HarnessModelFetchScene()
    let palette = try XCTUnwrap(scene.palette)
    let gate = AsyncGate()
    scene.provider.gates.set([gate])
    scene.provider.outcomes.set([.codex: .failed("応答がありません。")])

    XCTAssertEqual(section(palette.content, .codex)?.headerFetchAction, .fetch)
    XCTAssertEqual(section(palette.content, .codex)?.rows.map(\.id), ["codex/default"])
    palette.fetchModels(for: .codex, force: false)
    pumpMain(until: { scene.probeStore.status(for: .codex) == .fetching })
    palette.sync()
    XCTAssertEqual(section(palette.content, .codex)?.isFetching, true)

    gate.release()
    pumpMain(until: { scene.probeStore.status(for: .codex) != .fetching })
    palette.sync()
    XCTAssertEqual(
      section(palette.content, .codex)?.rows.map(\.id), ["codex/default", "codex/fetch-error"])
    XCTAssertEqual(row(palette, "codex/fetch-error")?.label, "応答がありません。")

    let fetched = HarnessModelChoice(
      configId: "model", currentValue: "gpt-5.4",
      options: [HarnessACPSelectOption(value: "gpt-5.4", name: "gpt-5.4")])
    scene.provider.outcomes.set([.codex: .fetched(choice: fetched, origin: .acp)])
    palette.fetchModels(for: .codex, force: false)
    pumpMain(until: { scene.probeStore.cacheRevision > 0 })
    palette.sync()
    XCTAssertNotNil(row(palette, "codex/option/gpt-5.4"))
    XCTAssertEqual(section(palette.content, .codex)?.headerFetchAction, .refetch)
  }

  func testAgyCandidatesSplitByPoolAndUncachedKeepsHeaderUsage() throws {
    let scene = HarnessModelFetchScene()
    let agy = try XCTUnwrap(section(try XCTUnwrap(scene.palette).content, .agy))
    XCTAssertNil(agy.headerPool, "枠ごとのサブ見出しへ使用量を移す")
    XCTAssertEqual(agy.groups.map { $0.pool?.id }, ["gemini", "claude-gpt"])
    XCTAssertEqual(
      agy.groups.map { $0.rows.map(\.id) },
      [
        ["agy/option/gemini-3-pro", "agy/option/gemini-3-flash"],
        ["agy/option/claude-sonnet-4-6"],
      ])

    let uncached = HarnessModelPopoverRows.build(
      HarnessModelPopoverRows.Input(
        catalog: DesignSceneFixtures.harnessPreviewCatalog(),
        state: DesignSceneFixtures.harnessModelTargetState(), query: "", isDraft: false,
        isSubmitting: false, quotasByKind: scene.usageStore.quotasByKind, probeStatuses: [:],
        policy: HarnessFallbackPolicyContext(
          threshold: .limitOnly, overagePolicy: .never, reservedPools: [],
          quotasByKind: scene.usageStore.quotasByKind, adapterStatuses: nil,
          modelHints: .empty, now: DesignSceneFixtures.designOpenedAt)),
      localization: LocalizationStore(language: .ja))
    XCTAssertEqual(section(uncached, .agy)?.headerPool?.id, "gemini")
  }

  func testFallbackSectionHeaderShowsReservedPoolOfUncachedCLI() {
    let catalog = HarnessModelCatalogSnapshot(
      entries: HarnessAgentKind.allCases.map { kind in
        HarnessModelCatalogEntry(
          kind: kind,
          adapterStatus: DesignSceneFixtures.harnessAdapterStatus(kind, available: true),
          resolvedOptions: .empty, isCurrentRoot: false)
      })
    let quotas = [
      HarnessFallbackFixtures.quota(
        .codex, pools: [HarnessFallbackFixtures.pool("codex", fiveHour: 30)]),
      HarnessFallbackFixtures.quota(
        .agy, pools: [HarnessFallbackFixtures.pool("gemini", fiveHour: 30)]),
    ]
    let policy = HarnessFallbackFixtures.policy(
      reserved: [HarnessQuotaPoolKey(kind: .codex, poolId: "codex")], quotas: quotas,
      available: nil)
    let content = HarnessModelPopoverRows.build(
      HarnessModelPopoverRows.Input(
        catalog: catalog, state: DesignSceneFixtures.harnessModelTargetState(),
        query: "my-custom-model", isDraft: true, isSubmitting: false,
        quotasByKind: policy.quotasByKind, probeStatuses: [:], policy: policy),
      localization: LocalizationStore(language: .ja))

    XCTAssertEqual(section(content, .codex)?.groups.map(\.id), ["codex/fallback"])
    XCTAssertEqual(section(content, .codex)?.headerPool?.id, "codex")
    XCTAssertEqual(section(content, .codex)?.isHeaderPoolReserved, true)
    XCTAssertEqual(section(content, .agy)?.isHeaderPoolReserved, false)
  }

  func testUnavailableModelsAreDimmedAndFollowQuotaChanges() throws {
    let scene = HarnessModelFetchScene()
    let palette = try XCTUnwrap(scene.palette)
    let opus = try XCTUnwrap(row(palette, "claude/option/claude-opus-4-7"))
    XCTAssertTrue(opus.isUnavailable, "Opus 専用の週間枠が上限")
    XCTAssertEqual(opus.trailing, "7d 100%", "見出しの基本枠に出ていない超過枠を示す")
    XCTAssertEqual(opus.trailingTone, .danger)
    XCTAssertEqual(row(palette, "claude/option/claude-sonnet-4-6")?.isUnavailable, false)

    scene.exhaustPlans()
    palette.sync()

    XCTAssertEqual(row(palette, "claude/option/claude-sonnet-4-6")?.isUnavailable, true)
    XCTAssertEqual(
      row(palette, "claude/option/claude-opus-4-7")?.trailing, "7d 100%",
      "見出しの基本枠が上限でも、見出しに出ていない別の超過枠を示す")
    XCTAssertEqual(row(palette, "agy/option/claude-sonnet-4-6")?.isUnavailable, true)
    XCTAssertEqual(row(palette, "agy/option/gemini-3-pro")?.isUnavailable, false)
  }

  func testOpenPopoverFollowsStoreChangesWithoutManualSync() throws {
    let scene = HarnessModelFetchScene()
    let palette = try XCTUnwrap(scene.palette)
    let gate = AsyncGate()
    scene.provider.gates.set([gate])
    _ = host(
      NSHostingView(
        rootView: HarnessModelPopoverCard(model: palette, maxHeight: 480)
          .frame(width: 400)
          .environment(\.localization, LocalizationStore(language: .ja))),
      size: NSSize(width: 420, height: 500))

    scene.exhaustPlans()
    pumpMain(
      until: { self.row(palette, "claude/option/claude-sonnet-4-6")?.isUnavailable == true },
      "利用枠の変化で減光する")

    palette.fetchModels(for: .codex, force: false)
    pumpMain(
      until: { self.section(palette.content, .codex)?.isFetching == true }, "取得状態の変化で取得中を示す")
    gate.release()
    pumpMain(
      until: { self.section(palette.content, .codex)?.isFetching == false }, "取得の完了で取得中を解く")
  }
}
