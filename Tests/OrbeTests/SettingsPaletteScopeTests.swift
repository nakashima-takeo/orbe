import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {

  fileprivate func ov(_ mutate: (inout SettingsLayer) -> Void) -> SettingsLayer {
    var l = SettingsLayer()
    mutate(&l)
    return l
  }

  private func captureScoped(_ p: SettingsPaletteModel) -> () -> [(SettingChange, SettingsScope)] {
    var applies: [(SettingChange, SettingsScope)] = []
    p.onApply = { applies.append(($0, $1)) }
    return { applies }
  }

  func testScopeRowTogglesScope() {
    let p = model()
    XCTAssertTrue(p.render.rows[0].label.contains("スコープ"))
    XCTAssertTrue(p.render.rows[0].label.contains("グローバル"), "既定はグローバル")
    XCTAssertFalse(p.render.rows[0].chevron, "スコープ行は chevron を持たない")
    p.render.selected = 0
    p.render.onActivate()
    XCTAssertTrue(p.render.rows[0].label.contains("この workspace"))
    _ = p.render.onRight()
    XCTAssertTrue(p.render.rows[0].label.contains("グローバル"))
    p.render.onLeft()
    XCTAssertTrue(p.render.rows[0].label.contains("この workspace"))
  }

  func testWorkspaceScopeApplyRoutesToWorkspace() {
    let p = model(fontSize: 12)
    let fontIdx = rootRow(.fontSize)
    let applies = captureScoped(p)
    p.render.selected = 0
    p.render.onActivate()
    p.render.selected = fontIdx
    _ = p.render.onRight()
    XCTAssertEqual(applies().last?.0, SettingChange(SettingKeys.fontSize, 13))
    XCTAssertEqual(applies().last?.1, .workspace)
    XCTAssertTrue(p.render.rows[fontIdx].label.contains("13pt"), "上書き値を表示")
    XCTAssertFalse(p.render.rows[fontIdx].inherited, "上書き中は継承マーク無し")
  }

  func testGlobalScopeApplyRoutesToGlobal() {
    let p = model(fontSize: 12)
    let applies = captureScoped(p)
    _ = p.render.onRight()
    XCTAssertEqual(applies().last?.0, SettingChange(SettingKeys.fontSize, 13))
    XCTAssertEqual(applies().last?.1, .global)
  }

  func testDeleteOnInheritedRowIsNoop() {
    let p = model(fontSize: 12)
    let fontIdx = rootRow(.fontSize)
    p.render.selected = 0
    p.render.onActivate()
    let applies = captureScoped(p)
    p.render.selected = fontIdx
    p.render.onDelete()
    XCTAssertTrue(applies().isEmpty, "上書きが無ければ delete は何もしない")
  }

  func testDeleteInGlobalScopeIsNoop() {
    let p = model(fontSize: 12)
    let applies = captureScoped(p)
    p.render.selected = rootRow(.fontSize)
    p.render.onDelete()
    XCTAssertTrue(applies().isEmpty)
  }

  func testGlobalScopeAnnotatesWorkspaceOverride() {
    let p = model(
      fontSize: 14, theme: .light,
      override: ov {
        $0[SettingKeys.fontSize] = 16
        $0[SettingKeys.theme] = .dark
      })
    let fontIdx = rootRow(.fontSize)
    let opacityIdx = rootRow(.backgroundOpacity)
    let themeIdx = rootRow(.theme)
    XCTAssertTrue(p.render.rows[fontIdx].label.contains("14pt"), "現在値は global 値（Enter の着地点）")
    XCTAssertEqual(
      p.render.rows[fontIdx].detail, "（この WS では 16pt）", "画面に効いている上書き値を muted 補足で注記")
    XCTAssertFalse(p.render.rows[fontIdx].label.contains("この WS では"), "注記は主値のラベルへ混ぜない")
    XCTAssertFalse(p.render.rows[fontIdx].inherited, "global スコープの注記行は淡色にしない")
    XCTAssertTrue(p.render.rows[themeIdx].label.contains("Light"))
    XCTAssertEqual(p.render.rows[themeIdx].detail, "（この WS では Dark）", "テーマ行も同じ書式で注記")
    XCTAssertNil(p.render.rows[opacityIdx].detail, "上書きの無い行には注記を出さない")
  }

  func testGlobalScopeSubpaletteHighlightsGlobalValueNotOverride() {
    let p = model(theme: .light, override: ov { $0[SettingKeys.theme] = .dark })
    moveToThemeRow(p)
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.map(\.label), ["  Auto", "  Dark", "● Light"])
    XCTAssertEqual(p.render.selected, 2, "global 値 Light の行に乗る（WS 上書き Dark ではない）")
  }

  func testInvalidWorkspaceThemeInheritsGlobalLabelMarkerAndSelection() throws {
    let data = Data(#"{"theme":"unknown","font-size":18}"#.utf8)
    let override = try JSONDecoder().decode(SettingsLayer.self, from: data)
    let palette = model(theme: .light, override: override)
    let theme = rootRow(.theme)
    XCTAssertNil(palette.render.rows[theme].detail)

    palette.render.selected = 0
    palette.render.onActivate()
    XCTAssertTrue(palette.render.rows[theme].inherited)
    XCTAssertTrue(palette.render.rows[theme].label.contains("Light"))
    palette.render.selected = theme
    palette.render.onActivate()
    XCTAssertEqual(palette.render.rows.map(\.label), ["  Auto", "  Dark", "● Light"])
    XCTAssertEqual(palette.render.selected, 2)
  }

  func testWorkspaceScopeShowsOverrideValuesAndInheritsTheRest() {
    let p = model(
      fontSize: 14, theme: .light, scope: .workspace,
      override: ov { $0[SettingKeys.fontSize] = 16 })
    let fontIdx = rootRow(.fontSize)
    let themeIdx = rootRow(.theme)
    XCTAssertTrue(p.render.rows[fontIdx].label.contains("16pt"), "上書き値そのものが現在値")
    XCTAssertNil(p.render.rows[fontIdx].detail, "注記を二重に出さない")
    XCTAssertFalse(p.render.rows[fontIdx].inherited)
    XCTAssertTrue(p.render.rows[themeIdx].label.contains("Light"), "テーマは global 継承")
    XCTAssertTrue(p.render.rows[themeIdx].inherited)
  }

}
