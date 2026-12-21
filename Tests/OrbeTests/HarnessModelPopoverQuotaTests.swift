import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `⌘M` のモデル候補の取得・再取得の導線と、利用枠に沿った候補の並べ方（`agy` の枠ごとのサブ見出し・上限到達の減光・
/// 見出しに出ていない超過枠の表示）を、本物の使用量ストアとモデル候補ストア越しに守る。
///
/// 壊れると何が起きるか: 未接続の CLI の候補を `⌘M` から取れない、取得中に何度も押せる、失敗が見えない。押しても
/// 何も起きない再取得ボタンが出る。上限に達したモデルが使える見た目のまま選ばれる、使用量が見出しから消える。
@MainActor
final class HarnessModelPopoverQuotaTests: PaletteCardWindowTestCase {
  private func row(_ palette: HarnessModelPaletteModel, _ id: String) -> HarnessModelPopoverRow? {
    palette.content.rows.first { $0.id == id }
  }

  private func section(
    _ content: HarnessModelPopoverContent, _ kind: HarnessAgentKind
  ) -> HarnessModelPopoverSection? {
    content.sections.first { $0.kind == kind }
  }

  /// 未取得の CLI は見出しの取得操作から候補を取得し、取得中は取得中状態になり、失敗は既定行直下に示し、
  /// 取得できたら候補を並べる。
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

  /// キャッシュ済みの CLI には見出しに再取得の操作を出すが、実接続で得た `agy` の正本は再取得しないので出さない。
  func testRefreshButtonIsHiddenForAuthoritativeAgyCache() throws {
    let scene = HarnessModelFetchScene()
    let palette = try XCTUnwrap(scene.palette)
    XCTAssertEqual(section(palette.content, .agy)?.headerFetchAction, .refetch, "近似の候補は再取得できる")
    XCTAssertNil(section(palette.content, .claude)?.headerFetchAction, "稼働中の親はライブ候補")

    let authoritative = HarnessModelChoice(
      configId: "model", currentValue: "gemini-3-pro",
      options: [HarnessACPSelectOption(value: "gemini-3-pro", name: "Gemini 3 Pro")])
    scene.provider.outcomes.set([.agy: .fetched(choice: authoritative, origin: .acp)])
    palette.fetchModels(for: .agy, force: true)
    pumpMain(until: { scene.probeStore.cacheRevision > 0 })
    palette.sync()

    XCTAssertNil(section(palette.content, .agy)?.headerFetchAction)
  }

  /// `agy` の候補は効く枠ごとのサブ見出しへ振り分け、候補が未取得のときは見出しの使用量を残す。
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
          now: DesignSceneFixtures.designOpenedAt)),
      localization: LocalizationStore(language: .ja))
    XCTAssertEqual(section(uncached, .agy)?.headerPool?.id, "gemini")
  }

  /// どの CLI にも一致しない語の救済節でも、未取得 CLI の見出しの代表枠が温存中なら使用率でなく `温存中` を示す。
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

  /// モデルに効く枠のどれかが上限ならその候補を減光し、見出しに出ていない超過枠を危険色で添える。利用枠が変われば
  /// 開いているポップオーバーへ反映する。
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

  /// 開いているポップオーバーは、手で同期しなくても利用枠と取得状態の変化に追従する。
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
