import XCTest

@testable import Orbe

extension SettingsRegistryTests {
  // MARK: - 表示順と網羅

  /// `rootOrder` は設定パレット root の表示順（セクション別: 外観 → エージェント → 通知 → ワークフロー）。
  func testRootOrderIsDisplayOrder() {
    XCTAssertEqual(
      SettingsRegistry.rootOrder.map(\.id),
      [
        .fontSize, .backgroundOpacity, .backgroundBlur, .cursorStyleBlink, .theme,
        .fontFamily, .tabTitleFontFamily, .emojiFont,
        .defaultAgent, .harnessDefaultAgent, .harnessApprovalPolicy, .agentStateIcons,
        .notificationSound, .notificationSoundVolume, .notificationSoundEnabled,
        .menuBarNotificationDuration,
        .worktreeDir, .scmAutoFetch, .browserLiveAutoOpen,
        .automationRunRetentionCount, .automationRunRetentionDays, .automationEventRetentionDays,
      ])
  }

  /// `rootOrder` は各セクション内で連続しており、全項目が対応セクションを持つ。
  func testRootOrderSectionsAreContiguous() {
    var seen: Set<SettingsPaletteModel.RootSection> = []
    var current: SettingsPaletteModel.RootSection?
    for descriptor in SettingsRegistry.rootOrder {
      guard let section = SettingsPaletteModel.rootSection(for: descriptor.id) else {
        XCTFail("rootOrder の項目 \(descriptor.id) にセクションが割り当てられていない")
        continue
      }
      if section != current {
        XCTAssertFalse(seen.contains(section), "セクション \(section) が分断されている")
        seen.insert(section)
        current = section
      }
    }
    XCTAssertEqual(seen, [.appearance, .agents, .notifications, .workflow])
  }

  /// `all` は SettingID の全 case を過不足なく含む。`rootOrder` はその部分集合で、差は
  /// **root に行を持たない項目の明示リスト**（`nonRootIDs`）とちょうど一致する
  /// ——「rootOrder が全 case を含む」を単に緩めると、行の書き漏れが検出されなくなる。
  func testAllCoversEverySettingIDAndRootOrderIsAllMinusTheNonRootSet() {
    let allIDs = Set(SettingID.allCases)
    XCTAssertEqual(Set(SettingsRegistry.all.map(\.id)), allIDs, "all が全 case を含む")
    XCTAssertEqual(
      SettingsRegistry.nonRootIDs,
      [
        .agentCommandClaude, .agentCommandCodex, .agentCommandAgy,
        .harnessAdapterCommandClaude, .harnessAdapterCommandCodex, .harnessAdapterCommandAgy,
        .harnessDefaultModelClaude, .harnessDefaultModelCodex, .harnessDefaultModelAgy,
        .notificationSoundCustomDone, .notificationSoundCustomWaiting,
        .notificationSoundCustomWaitingSameAsDone,
      ], "root に出さないのは、集約・奥のサブ面でだけ編集する項目だけ")
    XCTAssertEqual(
      Set(SettingsRegistry.rootOrder.map(\.id)), allIDs.subtracting(SettingsRegistry.nonRootIDs),
      "rootOrder は非掲載を除く全 case をちょうど覆う")
    XCTAssertEqual(
      SettingsRegistry.rootOrder.count,
      SettingID.allCases.count - SettingsRegistry.nonRootIDs.count,
      "rootOrder に重複は無い")
  }
}
