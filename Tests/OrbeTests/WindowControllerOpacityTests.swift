import AppKit
import XCTest

@testable import Orbe

final class WindowControllerOpacityTests: OrbeTestCase {

  override func tearDown() {
    NSApp.appearance = nil
    super.tearDown()
  }

  private func saveGlobal(_ mutate: (inout SettingsLayer) -> Void) {
    var l = SettingsLayer()
    mutate(&l)
    SettingsPersistence.saveGlobal(l)
  }

  private func override(_ mutate: (inout SettingsLayer) -> Void) -> SettingsLayer {
    var l = SettingsLayer()
    mutate(&l)
    return l
  }

  func testSyncReappliesAfterSettingsChange() {
    let wc = WindowController()
    XCTAssertFalse(wc.window.isOpaque, "起動時（既定 95%）は透過")
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.backgroundBlur, true))
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.backgroundOpacity, 100))
    wc.syncWindowOpacity()
    XCTAssertTrue(wc.window.isOpaque, "100% へ変更後の再適用で不透明")
    XCTAssertFalse(wc.chromeTranslucency.translucent, "chrome も不透明")
    XCTAssertEqual(wc.chromeTranslucency.effectiveOpacity, 1)
    XCTAssertFalse(wc.chromeTranslucency.blur, "不透明なら、ブラーがオンでも掛けない")
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.backgroundOpacity, 80))
    wc.syncWindowOpacity()
    XCTAssertFalse(wc.window.isOpaque, "80% へ変更後の再適用で再び透過")
    XCTAssertTrue(wc.chromeTranslucency.translucent, "chrome も透過")
    XCTAssertEqual(wc.chromeTranslucency.effectiveOpacity, 0.8, accuracy: 0.0001)
    XCTAssertTrue(wc.chromeTranslucency.blur, "透過なら、設定のブラーを掛ける")
  }

  func testRestoresWorkspaceOverrideFromDiskOnLaunch() {
    saveGlobal { $0[SettingKeys.backgroundOpacity] = 100 }
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "alpha", rootPath: "/tmp", activeTab: 0,
            tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)],
            settingsOverride: override { $0[SettingKeys.backgroundOpacity] = 80 })
        ]))
    let wc = WindowController()
    XCTAssertEqual(
      wc.activeEffectiveSettings()[SettingKeys.backgroundOpacity], 80, "復元した WS 上書きが実効設定へ結線される")
    wc.syncWindowOpacity()
    XCTAssertFalse(wc.window.isOpaque, "復元した実効 80% が窓透過を駆動する")
  }

  func testThemeSettingDrivesAppAppearance() {
    saveGlobal { $0[SettingKeys.theme] = .dark }
    let wc = WindowController()
    XCTAssertEqual(NSApp.appearance?.name, .darkAqua, "Dark → アプリ全体を darkAqua へ固定")
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.theme, ThemeMode.auto))
    wc.applyActiveWorkspaceConfig()
    XCTAssertNil(NSApp.appearance, "Auto（明示）→ nil（OS の外観設定へ追従）")
    wc.settingsStore.applyGlobal(SettingChange(id: .theme, value: nil))
    wc.applyActiveWorkspaceConfig()
    XCTAssertNil(NSApp.appearance, "未設定 → 既定 .auto で nil のまま")
  }

  func testEnteringAWorkspaceRegeneratesConfigForIt() throws {
    saveGlobal { $0[SettingKeys.fontSize] = 12 }
    let wc = WindowController()
    wc.current.settingsOverride = override { $0[SettingKeys.fontSize] = 30 }
    wc.applyActiveWorkspaceConfig()
    let constLines =
      "font-codepoint-map = \(EmojiPresentationRanges.confValue)=Noto Color Emoji\n"
      + "theme = light:OrbeLight,dark:OrbeDark\n"
    XCTAssertEqual(guiConfContent(), "font-size = 30\n" + constLines, "上書き WS では生成 conf が 30")
    wc.session.createWorkspace(name: "other", rootPath: "/tmp/ws-other")
    let otherTab = try XCTUnwrap(wc.activeTab)
    XCTAssertEqual(
      guiConfContent(), "font-size = 12\n" + constLines,
      "新 WS は global 継承——生成 conf が 12 へ再生成される（前 WS の 30 を持ち越さない）")

    wc.session.switchWorkspace(to: 0)
    XCTAssertEqual(
      guiConfContent(), "font-size = 30\n" + constLines,
      "切替でも再適用——上書きを持つ元 WS の 30 へ生成 conf が戻る")

    _ = wc.session.controlFocusTab(tabId: otherTab.id)
    XCTAssertEqual(
      guiConfContent(), "font-size = 12\n" + constLines,
      "別の WS のタブへ移っても再適用——移り先の 12 へ生成 conf が戻る")
  }

  private func guiConfContent() -> String {
    guard let url = GuiConfig.fileURL else {
      XCTFail("ハーネスが gui.conf の隔離先を配っていない")
      return ""
    }
    return (try? String(contentsOf: url, encoding: .utf8)) ?? "<no-file>"
  }
}
