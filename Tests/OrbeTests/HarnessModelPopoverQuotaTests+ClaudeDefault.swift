import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessModelPopoverQuotaTests {
  private func makeClaudeDefaultUsageStore(now: Date) throws -> HarnessUsageStore {
    let usageStore = HarnessUsageStore(provider: StubHarnessUsageProvider())
    usageStore.now = { now }
    let raw =
      #"{"pools":[{"poolId":"plan","state":"available","meters":["#
      + #"{"meterId":"five_hour","usedPercent":25,"window":"PT5H"}]},"#
      + #"{"poolId":"seven_day_opus","state":"exhausted","meters":["#
      + #"{"meterId":"seven_day_opus","usedPercent":100,"window":"P7D","status":"exceeded"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    usageStore.handleSignal(.quotaStatusUpdated(kind: .claude, status: status))
    return usageStore
  }

  private func makeClaudeDefaultCatalog(
    source: HarnessModelCatalogOptionSource, hints: HarnessQuotaModelHints
  ) -> HarnessModelCatalogSnapshot {
    let claudeOptions = [
      HarnessModelCatalogOption(
        value: "default", displayName: "Default", displayValue: "default"
      ),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-6", displayName: "Sonnet 4.6", displayValue: "claude-sonnet-4-6"),
    ]
    return HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(),
      resolvedOptions: [
        .claude: HarnessModelCatalogResolvedOptions(
          source: source, options: claudeOptions, currentModel: "default", quotaHints: hints)
      ],
      currentRootKind: .codex)
  }

  func testClaudeDefaultUsesDisplayedCatalogHintsWhenAnotherTabReportsSonnet() throws {
    let now = DesignSceneFixtures.designOpenedAt
    let usageStore = try makeClaudeDefaultUsageStore(now: now)
    var hints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    var source = HarnessModelCatalogOptionSource.live
    var reserved: Set<HarnessQuotaPoolKey> = []
    let signals = HarnessFallbackPolicySignals()
    let target = HarnessModelPaletteTarget(
      readState: {
        HarnessModelTargetState(
          currentKind: .codex, currentModel: "fake-small", modelSwitchBlocker: nil,
          parentHandoffBlocker: nil)
      },
      initialCatalog: makeClaudeDefaultCatalog(source: source, hints: hints),
      refreshCatalog: { self.makeClaudeDefaultCatalog(source: source, hints: hints) },
      applySelection: .async { .switched(kind: $0.kind, model: nil) },
      openAdapterSettings: { _ in },
      usageStore: usageStore, modelProbeStore: nil, previewNow: now, isDraft: false,
      policy: HarnessFallbackPolicyReader(
        signals: signals, reservedPools: { reserved },
        modelHints: { .init(claudeDefaultDescription: "Sonnet 4.6") }))
    let palette = try XCTUnwrap(
      HarnessModelPaletteModel(
        workspaceId: UUID(), tabId: 1, target: target,
        localization: LocalizationStore(language: .ja)))

    let defaultExhausted = try XCTUnwrap(row(palette, "claude/option/default"))
    XCTAssertTrue(defaultExhausted.isUnavailable, "判定用の候補に従い Opus の週間枠を参照する")
    XCTAssertEqual(defaultExhausted.trailing, "7d 100%")
    XCTAssertEqual(defaultExhausted.trailingTone, .danger)
    XCTAssertEqual(row(palette, "claude/option/claude-sonnet-4-6")?.isUnavailable, false)

    source = .cached
    reserved = [HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")]
    signals.bump()
    palette.sync()
    let defaultReserved = try XCTUnwrap(row(palette, "claude/option/default"))
    XCTAssertTrue(defaultReserved.isUnavailable)
    XCTAssertEqual(defaultReserved.trailing, L10n.string(.harnessUsageReservedInline, .ja))
    XCTAssertEqual(defaultReserved.trailingTone, .muted)

    hints = .empty
    signals.bump()
    palette.sync()
    let defaultCleared = try XCTUnwrap(row(palette, "claude/option/default"))
    XCTAssertFalse(defaultCleared.isUnavailable, "判定用の候補が空なら共通枠だけを参照する")
    XCTAssertNil(defaultCleared.trailing)
  }
}
