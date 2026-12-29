import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteTests: OrbeTestCase {
  func model(
    fontSize: Int? = nil, backgroundOpacity: Int? = nil, backgroundBlur: Bool? = nil,
    cursorStyleBlink: Bool? = nil,
    fontFamily: String? = nil, theme: ThemeMode? = nil,
    defaultAgent: String? = nil, agentCommandClaude: String? = nil, worktreeDir: String? = nil,
    menuBarNotificationDuration: Int? = nil,
    fontNames: [String] = [],
    agents: [String] = ["claude", "codex", "agy"],
    scope: SettingsScope = .global,
    override: SettingsLayer = SettingsLayer(),
    language: Language = .ja,
    hasResolvedCatalog: Bool = true
  ) -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = fontSize
    global[SettingKeys.backgroundOpacity] = backgroundOpacity
    global[SettingKeys.backgroundBlur] = backgroundBlur
    global[SettingKeys.cursorStyleBlink] = cursorStyleBlink
    global[SettingKeys.theme] = theme
    global[SettingKeys.fontFamily] = fontFamily
    global[SettingKeys.defaultAgent] = defaultAgent
    global[SettingKeys.agentCommandClaude] = agentCommandClaude
    global[SettingKeys.worktreeDir] = worktreeDir
    global[SettingKeys.menuBarNotificationDuration] = menuBarNotificationDuration
    return SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, global: global, override: override),
      fontNames: fontNames, agents: agents,
      localization: LocalizationStore(language: language),
      hasResolvedCatalog: hasResolvedCatalog)
  }

  func captureApply(_ p: SettingsPaletteModel) -> () -> SettingsLayer? {
    var applied: SettingsLayer?
    p.onApply = { change, _ in
      var layer = SettingsLayer()
      layer.apply(change)
      applied = layer
    }
    return { applied }
  }

  func moveToThemeRow(_ p: SettingsPaletteModel) {
    p.render.onDown()
    p.render.onDown()
    p.render.onDown()
    p.render.onDown()
  }

  func testRootDefaultsWhenUnset() {
    let p = model()
    let themeIdx = rootRow(.theme)
    let blurIdx = rootRow(.backgroundBlur)
    let agentIdx = rootRow(.defaultAgent)
    XCTAssertTrue(p.render.rows[themeIdx].label.contains("Auto"), "テーマ未設定は Auto（OS 追従）を表示")
    XCTAssertTrue(p.render.rows[blurIdx].label.contains("オン"), "ブラー未設定は既定のオンを表示")
    XCTAssertTrue(
      p.render.rows[agentIdx].label.contains("claude"), "エージェント未設定は解決済みデフォルト（検出先頭）を表示")
    XCTAssertFalse(p.render.rows[agentIdx].label.contains("（未設定）"))
  }

  func testFontSizeRowEnterAndLeftElsewhereAreNoop() {
    let p = model(fontSize: 12)
    let applied = captureApply(p)
    p.render.onActivate()
    moveToThemeRow(p)
    p.render.onLeft()
    XCTAssertNil(applied())
  }

  func rootRow(_ id: SettingID) -> Int {
    model().rootRowIndex(for: id)!
  }

  func testSteppersMoveByTheirStepAndStopAtTheSpecBounds() {
    struct Stepper {
      let id: SettingID
      let key: DefaultedSettingKey<Int>
      let low: Int
      let high: Int
      let step: Int
    }
    let steppers = [
      Stepper(id: .fontSize, key: SettingKeys.fontSize, low: 6, high: 72, step: 1),
      Stepper(
        id: .backgroundOpacity, key: SettingKeys.backgroundOpacity, low: 20, high: 100, step: 1),
      Stepper(
        id: .menuBarNotificationDuration, key: SettingKeys.menuBarNotificationDuration,
        low: 5, high: 180, step: 5),
    ]
    for s in steppers {
      func press(from value: Int, _ key: (SettingsPaletteModel) -> Void) -> Int? {
        var global = SettingsLayer()
        global[s.key] = value
        let p = SettingsPaletteModel(
          values: ScopedSettingsValues(scope: .global, global: global, override: SettingsLayer()),
          fontNames: [], agents: [], localization: LocalizationStore(language: .ja))
        let applied = captureApply(p)
        p.render.selected = rootRow(s.id)
        key(p)
        return applied()?[s.key]
      }
      let right: (SettingsPaletteModel) -> Void = { _ = $0.render.onRight() }
      let left: (SettingsPaletteModel) -> Void = { $0.render.onLeft() }
      let mid = s.low + s.step
      XCTAssertEqual(press(from: mid, right), mid + s.step, "\(s.id): → は刻み幅だけ増える")
      XCTAssertEqual(press(from: mid, left), s.low, "\(s.id): ← は刻み幅だけ減る")
      XCTAssertNil(press(from: s.high, right), "\(s.id): 上端で → は書かない")
      XCTAssertNil(press(from: s.low, left), "\(s.id): 下端で ← は書かない")
    }
  }

  func testThemeSubpaletteShowsFixedThreeRows() {
    let p = model()
    moveToThemeRow(p)
    p.render.onActivate()
    XCTAssertEqual(p.render.breadcrumb, "‹ テーマ")
    XCTAssertFalse(p.render.fieldVisible, "theme サブパレットに絞り込み入力欄は無い")
    XCTAssertEqual(p.render.rows.map(\.label), ["● Auto", "  Dark", "  Light"])
    XCTAssertEqual(p.render.selected, 0, "未設定（Auto）の行が初期ハイライト")
  }

  func testThemeSelectDarkAppliesAndReturnsToRoot() {
    let p = model()
    moveToThemeRow(p)
    p.render.onActivate()
    p.render.onDown()
    let applied = captureApply(p)
    p.render.onActivate()
    XCTAssertEqual(applied()?.theme, .dark)
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
    XCTAssertTrue(p.render.rows[rootRow(.theme)].label.contains("Dark"), "root へ戻りテーマ行が更新される")
  }

  func testThemeSelectAutoAppliesExplicitAuto() {
    let p = model(theme: .light)
    moveToThemeRow(p)
    p.render.onActivate()
    p.render.onUp()
    p.render.onUp()
    let applied = captureApply(p)
    p.render.onActivate()
    XCTAssertEqual(applied()?.theme, .auto)
    XCTAssertTrue(p.render.rows[rootRow(.theme)].label.contains("Auto"), "テーマ行は Auto 表示へ")
  }

  func testEscStagedBack() {
    let p = model()
    var dismissed = false
    p.onDismiss = { dismissed = true }
    moveToThemeRow(p)
    p.render.onActivate()
    p.render.onEscape()
    XCTAssertFalse(dismissed)
    XCTAssertNil(p.render.breadcrumb, "root に breadcrumb は無い")
    p.render.onEscape()
    XCTAssertTrue(dismissed)
  }

  func testReturnFromThemeRestoresSelectionAndFocus() {
    let p = model()
    let themeIdx = rootRow(.theme)
    moveToThemeRow(p)
    p.render.onActivate()
    let tokenInTheme = p.render.focusToken
    p.render.onLeft()
    XCTAssertEqual(p.render.selected, themeIdx, "潜った「テーマ」行へ選択を復元（0 リセットしない）")
    XCTAssertGreaterThan(p.render.focusToken, tokenInTheme, "root カードへ focus を取り戻す")
  }

  func testScrimTapDismisses() {
    let p = model()
    var dismissed = false
    p.onDismiss = { dismissed = true }
    p.render.onScrimTap()
    XCTAssertTrue(dismissed)
  }
}

extension SettingsLayer {
  var backgroundOpacity: Int? { self[SettingKeys.backgroundOpacity] }
  var backgroundBlur: Bool? { self[SettingKeys.backgroundBlur] }
  var cursorStyleBlink: Bool? { self[SettingKeys.cursorStyleBlink] }
  var theme: ThemeMode? { self[SettingKeys.theme] }
  var fontFamily: String? { self[SettingKeys.fontFamily] }
}
