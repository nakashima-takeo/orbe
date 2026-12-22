import AppKit
import XCTest

@testable import Orbe

/// NSWindow 背景透過の橋渡し（WindowController+Opacity）の検証。
///
/// 実 window への適用（`syncWindowOpacity` → `window.isOpaque`）は WindowController の構築を要し、
/// **libghostty ランタイムを起動する**（GhosttyKit 必須）。設定は in-memory SSOT（`settingsStore`）を通す。
final class WindowControllerOpacityTests: OrbeTestCase {

  override func tearDown() {
    NSApp.appearance = nil  // theme テストの外観強制をプロセスグローバルへ残さない
    super.tearDown()
  }

  /// global 層をディスクへ書く（WindowController 起動時に settingsStore が読む）。
  private func saveGlobal(_ mutate: (inout SettingsLayer) -> Void) {
    var l = SettingsLayer()
    mutate(&l)
    SettingsPersistence.saveGlobal(l)
  }

  /// WS 上書き層を組む。
  private func override(_ mutate: (inout SettingsLayer) -> Void) -> SettingsLayer {
    var l = SettingsLayer()
    mutate(&l)
    return l
  }

  // MARK: - 実 window への適用（GhosttyKit 必須）

  /// 100%（完全不透明）を保存して起動すると窓は不透明。
  func testFullyOpaqueSettingAppliesOpaqueWindow() {
    saveGlobal { $0[SettingKeys.backgroundOpacity] = 100 }
    let wc = WindowController()
    XCTAssertTrue(wc.window.isOpaque, "100% → isOpaque=true")
  }

  /// settings 変更（in-memory SSOT）後に syncWindowOpacity を呼ぶと、窓の透過と、chrome の透過・ブラーが再適用される。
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

  // MARK: - chrome 各面へ配る透過ホルダーへの結線

  func testSyncReappliesChromeTranslucencyFromSettings() {
    saveGlobal {
      $0[SettingKeys.backgroundOpacity] = 80
      $0[SettingKeys.backgroundBlur] = true
    }
    let wc = WindowController()
    wc.syncWindowOpacity()
    XCTAssertTrue(wc.chromeTranslucency.translucent, "80% → 透過")
    XCTAssertEqual(wc.chromeTranslucency.effectiveOpacity, 0.8, accuracy: 0.0001, "80% → 0.8")
    XCTAssertTrue(wc.chromeTranslucency.blur, "backgroundBlur=true が settings 由来で通る")

    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.backgroundOpacity, 100))
    wc.syncWindowOpacity()
    XCTAssertFalse(wc.chromeTranslucency.translucent, "100% → 非透過へ畳む")
    XCTAssertEqual(wc.chromeTranslucency.effectiveOpacity, 1, "100% → 1.0")
    XCTAssertFalse(wc.chromeTranslucency.blur, "不透明時は blur 希望でも false へ畳む")
  }

  // MARK: - workspace 上書きが実効設定を駆動する

  /// ディスクに保存された settingsOverride が起動復元で実効設定へ結線される。
  func testRestoresWorkspaceOverrideFromDiskOnLaunch() {
    saveGlobal { $0[SettingKeys.backgroundOpacity] = 100 }  // global＝不透明
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "alpha", rootPath: "/tmp", activeTab: 0,
            tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)],
            settingsOverride: override { $0[SettingKeys.backgroundOpacity] = 80 })  // WS 上書き＝透過
        ]))
    let wc = WindowController()  // 上記をディスクから復元
    XCTAssertEqual(
      wc.activeEffectiveSettings()[SettingKeys.backgroundOpacity], 80, "復元した WS 上書きが実効設定へ結線される")
    wc.syncWindowOpacity()
    XCTAssertFalse(wc.window.isOpaque, "復元した実効 80% が窓透過を駆動する")
  }

  /// 初回起動（workspaces.json なし・復元なし）でも反映集約点を通り、gui.conf に常時 emit の
  /// 2 行（emoji-font の font-codepoint-map → theme 定数行）が載る。
  func testFreshLaunchWritesThemeConstantLine() {
    _ = WindowController()
    XCTAssertEqual(
      guiConfContent(),
      "font-codepoint-map = \(EmojiPresentationRanges.confValue)=Noto Color Emoji\n"
        + "theme = light:OrbeLight,dark:OrbeDark\n")
  }

  /// テーマ設定（外観スイッチ）が反映集約点で `NSApp.appearance` を駆動する。
  func testThemeSettingDrivesAppAppearance() {
    saveGlobal { $0[SettingKeys.theme] = .dark }
    let wc = WindowController()
    XCTAssertEqual(NSApp.appearance?.name, .darkAqua, "Dark → アプリ全体を darkAqua へ固定")
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.theme, ThemeMode.auto))
    wc.applyActiveWorkspaceConfig()
    XCTAssertNil(NSApp.appearance, "Auto（明示）→ nil（OS の外観設定へ追従）")
    wc.settingsStore.applyGlobal(SettingChange(id: .theme, value: nil))  // 未設定へ
    wc.applyActiveWorkspaceConfig()
    XCTAssertNil(NSApp.appearance, "未設定 → 既定 .auto で nil のまま")
  }

  /// 上書きを持つ WS から新規 WS を作ると、実効設定は global へ戻り生成 conf も global で再生成される。WS の切替でも、別の WS の
  /// タブへ移る操作（`focus_tab`。`open_file`・`open_diff` も同じ命令を通る）でも、移り先の実効設定で再生成される。
  func testEnteringAWorkspaceRegeneratesConfigForIt() throws {
    saveGlobal { $0[SettingKeys.fontSize] = 12 }  // global
    let wc = WindowController()
    wc.current.settingsOverride = override { $0[SettingKeys.fontSize] = 30 }  // WS0 上書き
    wc.applyActiveWorkspaceConfig()
    let constLines =
      "font-codepoint-map = \(EmojiPresentationRanges.confValue)=Noto Color Emoji\n"
      + "theme = light:OrbeLight,dark:OrbeDark\n"
    XCTAssertEqual(guiConfContent(), "font-size = 30\n" + constLines, "上書き WS では生成 conf が 30")
    wc.createWorkspace(name: "other", rootPath: "/tmp/ws-other")  // 上書き無しの新 WS がアクティブに
    let otherTab = try XCTUnwrap(wc.activeTab)
    XCTAssertEqual(
      guiConfContent(), "font-size = 12\n" + constLines,
      "新 WS は global 継承——生成 conf が 12 へ再生成される（前 WS の 30 を持ち越さない）")

    // 切替（activateCurrent）でも実効設定を再適用する。ここが切れると WS ごとのテーマ・フォント・
    // gui.conf が切替に追従しなくなるが、実効値を都度算出する assert では気づけない（生成物で見る）。
    wc.switchWorkspace(to: 0)
    XCTAssertEqual(
      guiConfContent(), "font-size = 30\n" + constLines,
      "切替でも再適用——上書きを持つ元 WS の 30 へ生成 conf が戻る")

    _ = wc.controlFocusTab(tabId: otherTab.id)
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
