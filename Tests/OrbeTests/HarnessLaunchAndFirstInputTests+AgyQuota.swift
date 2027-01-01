import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testModelPaletteUsesTheAgyQuotaOfTheOpenedWorkspace() throws {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandAgy] = "a acp"
    var workspace = SettingsLayer()
    workspace[SettingKeys.harnessAdapterCommandAgy] = "b acp"
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: workspace)
      ], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let model = "gemini-x"
    wc.harnessHubRegistry.recordSessionModelChoice(
      .init(configId: "model", currentValue: model, options: [.init(value: model, name: model)]),
      from: wc.harnessRuntime.probeSource(for: .agy, workspaceId: wc.current.id).inDirectory(
        repo.root))
    let (_, stream) = try launchDraft(in: wc)
    let store = wc.harnessRuntime.usageStore
    pumpMain(until: { store.canRefreshManually }, "使用量を手動更新できる状態")

    for isExhausted in [true, false] {
      for (command, percent) in [
        ("b acp", isExhausted ? 100 : 10), ("a acp", isExhausted ? 10 : 100),
      ] {
        HarnessFallbackFixtures.load(agyUsage: percent, of: command, from: provider, into: store)
      }
      XCTAssertEqual(
        store.quota(for: .agy).pools.first?.fiveHour?.usedPercent, isExhausted ? 10 : 100)

      stream.openModelPalette()
      let content = try XCTUnwrap(wc.model.harnessModelPalette).content
      XCTAssertEqual(
        content.rows.first { $0.id == "agy/option/\(model)" }?.isUnavailable, isExhausted)
      XCTAssertEqual(
        content.sections.first { $0.kind == .agy }?.headerPool?.fiveHour?.usedPercent,
        isExhausted ? 100 : 10)
      wc.dismissPalette()
    }
  }
}
