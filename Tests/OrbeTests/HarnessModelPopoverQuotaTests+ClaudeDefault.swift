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

  private func makeClaudeDefaultCatalog(desc: String?) -> HarnessModelCatalogSnapshot {
    let claudeOptions = [
      HarnessModelCatalogOption(
        value: "default", displayName: "Default", displayValue: "default", description: desc),
      HarnessModelCatalogOption(
        value: "claude-sonnet-4-6", displayName: "Sonnet 4.6", displayValue: "claude-sonnet-4-6"),
    ]
    return HarnessModelCatalog.build(
      adapterStatuses: HarnessFallbackFixtures.statuses(),
      resolvedOptions: [
        .claude: HarnessModelCatalogResolvedOptions(
          source: .live, options: claudeOptions, currentModel: "default")
      ],
      currentRootKind: .claude)
  }

  func testClaudeDefaultRowReflectsModelWeeklyQuotaAndOverridesHintsFromCatalog() throws {
    let now = DesignSceneFixtures.designOpenedAt
    let usageStore = try makeClaudeDefaultUsageStore(now: now)
    var currentDesc: String? = "Opus 4.6 · Most capable"
    var reserved: Set<HarnessQuotaPoolKey> = []
    let signals = HarnessFallbackPolicySignals()
    let target = HarnessModelPaletteTarget(
      readState: {
        HarnessModelTargetState(
          currentKind: .claude, currentModel: "default", modelSwitchBlocker: nil,
          parentHandoffBlocker: nil)
      },
      initialCatalog: makeClaudeDefaultCatalog(desc: currentDesc),
      refreshCatalog: { self.makeClaudeDefaultCatalog(desc: currentDesc) },
      applySelection: .async { .switched(kind: $0.kind, model: nil) },
      openAdapterSettings: { _ in },
      usageStore: usageStore, modelProbeStore: nil, previewNow: now, isDraft: false,
      policy: HarnessFallbackPolicyReader(
        signals: signals, reservedPools: { reserved }, modelHints: { .empty }))
    let palette = try XCTUnwrap(
      HarnessModelPaletteModel(
        workspaceId: UUID(), tabId: 1, target: target,
        localization: LocalizationStore(language: .ja)))

    let defaultExhausted = try XCTUnwrap(row(palette, "claude/option/default"))
    XCTAssertTrue(defaultExhausted.isUnavailable, "catalog の description で seven_day_opus 上限が効く")
    XCTAssertEqual(defaultExhausted.trailing, "7d 100%")
    XCTAssertEqual(defaultExhausted.trailingTone, .danger)
    XCTAssertEqual(row(palette, "claude/option/claude-sonnet-4-6")?.isUnavailable, false)

    reserved = [HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")]
    signals.bump()
    palette.sync()
    let defaultReserved = try XCTUnwrap(row(palette, "claude/option/default"))
    XCTAssertTrue(defaultReserved.isUnavailable)
    XCTAssertEqual(defaultReserved.trailing, L10n.string(.harnessUsageReservedInline, .ja))
    XCTAssertEqual(defaultReserved.trailingTone, .muted)

    currentDesc = nil
    signals.bump()
    palette.sync()
    let defaultCleared = try XCTUnwrap(row(palette, "claude/option/default"))
    XCTAssertFalse(defaultCleared.isUnavailable, "非空 catalog の description nil で古いヒントを上書き解消する")
    XCTAssertNil(defaultCleared.trailing)
  }
}
