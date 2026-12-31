import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SettingsPaletteHarnessFallbackTests {
  func testAgyPriorityUsesTheQuotaOfTheOpenedWorkspace() throws {
    let configStore = HarnessConfigStore.open()
    defer { configStore.close() }
    try configStore.setGlobalFallbackPriority([
      HarnessFallbackCandidate(kind: .agy, model: "gemini-x")
    ])
    let limit = L10n.string(.settingsHarnessFallbackStatusLimit, .ja)
    for isExhausted in [true, false] {
      let usageStore = HarnessFallbackFixtures.agyUsageStore([
        ("b acp", isExhausted ? 100 : 10), ("a acp", isExhausted ? 10 : 100),
      ])
      XCTAssertEqual(
        usageStore.quota(for: .agy).pools.first?.fiveHour?.usedPercent, isExhausted ? 10 : 100)
      let context = HarnessSettingsContext(
        configStore: configStore, workspaceId: workspaceId, workspaceName: "orbe-ws",
        repositoryTarget: nil, userRoot: TestScratch.caseDir,
        scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in }, usageStore: usageStore)
      let palette = makePalette(context: context)
      for (command, scope) in [("a acp", SettingsScope.global), ("b acp", .workspace)] {
        palette.values.apply(
          SettingChange(SettingKeys.harnessAdapterCommandAgy, command), scope: scope)
      }
      palette.openSubpalette(.harnessFallback)

      let texts = try renderRowTexts(palette.render.rows[row("gemini-x (agy)", in: palette)])
      XCTAssertEqual(texts.contains(limit), isExhausted)
      XCTAssertEqual(texts.contains("5h 10%"), !isExhausted)
    }
  }
}
