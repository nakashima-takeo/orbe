import Foundation
import XCTest

@testable import Orbe

extension HarnessModelPopoverQuotaTests {
  func testHeaderFetchActionConditionsAndFailureRowPlacement() throws {
    verifyUnavailableEntrySections()
    verifyAvailableAndFallbackHeaderActions()
    verifyFailureRowsInUncachedAndFilteredSections()
    verifyFailureRowsInCachedSplitAndUnavailableSections()
  }

  private func verifyUnavailableEntrySections() {
    let claudeLive = HarnessModelCatalogResolvedOptions(
      source: .live,
      options: [
        HarnessModelCatalogOption(
          value: "claude-opus-4-7", displayName: "Opus", displayValue: "claude-opus-4-7")
      ])
    let codexBorrowedLive = HarnessModelCatalogResolvedOptions(
      source: .live,
      options: [
        HarnessModelCatalogOption(value: "gpt-5.4", displayName: "GPT", displayValue: "gpt-5.4")
      ])
    let agyAuthoritative = HarnessModelCatalogResolvedOptions(
      source: .cached,
      options: [
        HarnessModelCatalogOption(
          value: "gemini-3-pro", displayName: "Gemini", displayValue: "gemini-3-pro")
      ],
      currentModel: "gemini-3-pro")
    let unavailableCatalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.claude, .codex, .agy]),
      resolvedOptions: [
        .claude: claudeLive, .codex: codexBorrowedLive, .agy: agyAuthoritative,
      ],
      currentRootKind: .claude)

    let allBlockedContent = buildPopoverContent(
      catalog: unavailableCatalog, query: "", isDraft: false, isSubmitting: false,
      probeStatuses: [
        .claude: .failed("live err"), .codex: .failed("borrowed err"), .agy: .failed("auth err"),
      ])
    XCTAssertNil(section(allBlockedContent, .claude)?.headerFetchAction, "ライブ親は取得ボタンを出さない")
    XCTAssertNil(section(allBlockedContent, .codex)?.headerFetchAction, "他タブライブ借用は取得ボタンを出さない")
    XCTAssertNil(section(allBlockedContent, .agy)?.headerFetchAction, "agy 正本キャッシュは取得ボタンを出さない")
    XCTAssertFalse(
      allBlockedContent.rows.contains { $0.style == .error },
      "取得不可セクションには probeStatuses の失敗行を露出しない")
  }

  private func verifyAvailableAndFallbackHeaderActions() {
    let mixedCatalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.codex, .agy]),
      resolvedOptions: [
        .claude: .empty,
        .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(
          source: .cached,
          options: [
            HarnessModelCatalogOption(
              value: "gemini-3-pro", displayName: "Gemini", displayValue: "gemini-3-pro")
          ],
          currentModel: nil),
      ],
      currentRootKind: nil)

    let normal = buildPopoverContent(
      catalog: mixedCatalog, query: "", isDraft: true, isSubmitting: false, probeStatuses: [:])
    XCTAssertNil(section(normal, .claude)?.headerFetchAction, "未導入 CLI は取得ボタンを出さない")
    XCTAssertEqual(section(normal, .codex)?.headerFetchAction, .fetch)
    XCTAssertEqual(section(normal, .agy)?.headerFetchAction, .refetch)

    let submitting = buildPopoverContent(
      catalog: mixedCatalog, query: "", isDraft: true, isSubmitting: true,
      probeStatuses: [.codex: .failed("一時失敗"), .agy: .failed("再取得失敗")])
    XCTAssertNil(section(submitting, .codex)?.headerFetchAction, "送信中は取得ボタンを隠す")
    XCTAssertNil(section(submitting, .agy)?.headerFetchAction, "送信中は再取得ボタンを隠す")
    XCTAssertEqual(
      section(submitting, .codex)?.rows.last?.id, "codex/fetch-error",
      "構造的に取得可能なセクションは送信中も失敗行を保つ")
    XCTAssertEqual(section(submitting, .agy)?.rows.last?.id, "agy/fetch-error")

    let fallbackNormal = buildPopoverContent(
      catalog: mixedCatalog, query: "brand-new-model", isDraft: true, isSubmitting: false,
      probeStatuses: [.codex: .failed("接続失敗")])
    XCTAssertEqual(section(fallbackNormal, .codex)?.headerFetchAction, .fetch)
    XCTAssertEqual(
      section(fallbackNormal, .codex)?.rows.map(\.id),
      ["codex/custom/brand-new-model", "codex/fetch-error"])
    XCTAssertNil(fallbackNormal.emptyMessage)

    let fallbackSubmitting = buildPopoverContent(
      catalog: mixedCatalog, query: "brand-new-model", isDraft: true, isSubmitting: true,
      probeStatuses: [.codex: .failed("接続失敗")])
    XCTAssertNil(section(fallbackSubmitting, .codex)?.headerFetchAction, "救済節も送信中は取得ボタンを隠す")
  }

  private func verifyFailureRowsInUncachedAndFilteredSections() {
    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.codex]),
      resolvedOptions: [.claude: .empty, .codex: .empty, .agy: .empty],
      currentRootKind: nil)
    let failed: [HarnessAgentKind: HarnessModelProbeStatus] = [.codex: .failed("取得失敗")]

    let draftListed = buildPopoverContent(
      catalog: catalog, query: "", isDraft: true, isSubmitting: false, probeStatuses: failed,
      currentKind: .codex, currentModel: "codex-draft-1")
    XCTAssertEqual(
      section(draftListed, .codex)?.rows.map(\.id),
      ["codex/current", "codex/default", "codex/fetch-error"])
    let errorRow = section(draftListed, .codex)?.rows.last
    XCTAssertEqual(errorRow?.style, .error)
    XCTAssertEqual(errorRow?.isEnabled, false)
    XCTAssertEqual(errorRow?.dimsAsDisabled, false)

    let scopedJa = buildPopoverContent(
      catalog: catalog, query: "codex 既定", isDraft: false, isSubmitting: false,
      probeStatuses: failed, language: .ja)
    XCTAssertEqual(
      section(scopedJa, .codex)?.rows.map(\.id),
      ["codex/default", "codex/custom/既定", "codex/fetch-error"])

    let scopedEn = buildPopoverContent(
      catalog: catalog, query: "codex Default", isDraft: false, isSubmitting: false,
      probeStatuses: failed, language: .en)
    XCTAssertEqual(
      section(scopedEn, .codex)?.rows.map(\.id),
      ["codex/default", "codex/custom/Default", "codex/fetch-error"])

    let filteredDraft = buildPopoverContent(
      catalog: catalog, query: "draft-1", isDraft: true, isSubmitting: false,
      probeStatuses: failed, currentKind: .codex, currentModel: "codex-draft-1")
    XCTAssertEqual(
      section(filteredDraft, .codex)?.rows.map(\.id), ["codex/current", "codex/fetch-error"])

    let scopedCustom = buildPopoverContent(
      catalog: catalog, query: "codex my-model", isDraft: false, isSubmitting: false,
      probeStatuses: failed)
    XCTAssertEqual(
      section(scopedCustom, .codex)?.rows.map(\.id),
      ["codex/custom/my-model", "codex/fetch-error"])
  }

  private func verifyFailureRowsInCachedSplitAndUnavailableSections() {
    let agyOptions = [
      HarnessModelCatalogOption(
        value: "gemini-3-pro", displayName: "Gemini", displayValue: "gemini-3-pro"),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-6", displayName: "Sonnet", displayValue: "claude-sonnet-4-6"),
    ]
    let catalog = HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(available: [.agy]),
      resolvedOptions: [
        .claude: .empty, .codex: .empty,
        .agy: HarnessModelCatalogResolvedOptions(source: .cached, options: agyOptions),
      ],
      currentRootKind: nil)
    let agyQuota = HarnessFallbackFixtures.quota(
      .agy,
      pools: [
        HarnessFallbackFixtures.pool("gemini", label: "Gemini Models", fiveHour: 20),
        HarnessFallbackFixtures.pool("claude-gpt", label: "Claude & GPT", fiveHour: 30),
      ])
    let failed: [HarnessAgentKind: HarnessModelProbeStatus] = [.agy: .failed("再取得失敗")]

    let matched = buildPopoverContent(
      catalog: catalog, query: "sonnet", isDraft: false, isSubmitting: false,
      probeStatuses: failed, quotas: [agyQuota])
    XCTAssertEqual(
      section(matched, .agy)?.rows.map(\.id),
      ["agy/option/claude-sonnet-4-6", "agy/fetch-error"])

    let unmatched = buildPopoverContent(
      catalog: catalog, query: "zzzz-no-hit", isDraft: false, isSubmitting: false,
      probeStatuses: failed, quotas: [agyQuota])
    XCTAssertNil(section(unmatched, .agy), "本体行 0 件では失敗行のみのセクションを出さない")
    XCTAssertNotNil(unmatched.emptyMessage)
  }

  private func buildPopoverContent(
    catalog: HarnessModelCatalogSnapshot,
    query: String,
    isDraft: Bool,
    isSubmitting: Bool,
    probeStatuses: [HarnessAgentKind: HarnessModelProbeStatus],
    quotas: [HarnessCLIQuota] = [],
    currentKind: HarnessAgentKind? = .claude,
    currentModel: String? = nil,
    language: Language = .ja
  ) -> HarnessModelPopoverContent {
    let policy = HarnessFallbackFixtures.policy(quotas: quotas, available: nil)
    return HarnessModelPopoverRows.build(
      HarnessModelPopoverRows.Input(
        catalog: catalog,
        state: HarnessModelTargetState(
          currentKind: currentKind, currentModel: currentModel,
          modelSwitchBlocker: nil, parentHandoffBlocker: nil),
        query: query, isDraft: isDraft, isSubmitting: isSubmitting,
        quotasByKind: policy.quotasByKind, probeStatuses: probeStatuses, policy: policy),
      localization: LocalizationStore(language: language))
  }
}
