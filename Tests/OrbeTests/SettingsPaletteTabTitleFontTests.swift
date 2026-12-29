import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {

  private var tabTitleFontRow: Int { rootRow(.tabTitleFontFamily) }

  private func tabTitleModel(
    tabTitleFontFamily: String? = nil, allFontNames: [String] = ["Helvetica", "Menlo"],
    scope: SettingsScope = .global, override: SettingsLayer = SettingsLayer()
  ) -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.tabTitleFontFamily] = tabTitleFontFamily
    return SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, global: global, override: override),
      fontNames: [], allFontNames: allFontNames, agents: [],
      localization: LocalizationStore(language: .ja))
  }

  func testTabTitleFontDrillInShowsAllFamiliesWithResetRow() {
    let p = tabTitleModel()
    p.render.selected = tabTitleFontRow
    p.render.onActivate()
    XCTAssertEqual(p.render.breadcrumb, "‹ タブタイトルのフォント")
    XCTAssertTrue(p.render.fieldIsFilter, "絞り込み入力欄あり（font サブと同基盤）")
    XCTAssertEqual(
      p.render.rows.map(\.label), ["● 既定（システム等幅）", "  Helvetica", "  Menlo"],
      "先頭は解除行（着地値を名乗る）・続いてプロポーショナル込みの全 family")
    XCTAssertEqual(p.render.selected, 0, "未設定なら解除行が初期ハイライト")
  }

  func testTabTitleFontFilterAndApply() {
    let p = tabTitleModel()
    p.render.selected = tabTitleFontRow
    p.render.onActivate()
    p.render.query = "helv"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.map(\.label), ["  Helvetica"], "大小無視で絞り込み・解除行は消える")
    let applied = captureApply(p)
    p.render.onActivate()
    XCTAssertEqual(applied()?[SettingKeys.tabTitleFontFamily], "Helvetica")
    XCTAssertEqual(p.render.selected, tabTitleFontRow, "適用後はタブタイトルフォント行へ選択を復元")
    XCTAssertTrue(p.render.rows[tabTitleFontRow].label.contains("Helvetica"))
  }

  func testTabTitleFontResetRowAppliesNil() {
    let p = tabTitleModel(tabTitleFontFamily: "Menlo")
    p.render.selected = tabTitleFontRow
    p.render.onActivate()
    var appliedFamily: String? = "SENTINEL"
    p.onApply = { change, _ in
      var layer = SettingsLayer()
      layer[SettingKeys.tabTitleFontFamily] = "SENTINEL"
      layer.apply(change)
      appliedFamily = layer[SettingKeys.tabTitleFontFamily]
    }
    p.render.selected = 0
    p.render.onActivate()
    XCTAssertNil(appliedFamily, "解除＝nil 代入")
    XCTAssertTrue(p.render.rows[tabTitleFontRow].label.contains("既定（システム等幅）"), "root 表示は既定へ戻る")
  }

  func testTabTitleFontResetRowLabelFollowsScopeLandingValue() {
    let p = tabTitleModel(tabTitleFontFamily: "Menlo", scope: .workspace)
    p.render.selected = tabTitleFontRow
    p.render.onActivate()
    XCTAssertEqual(p.render.rows[0].label, "  グローバルを継承（Menlo）", "継承先の global 値を出す")
  }

  func testTabTitleFontUnresolvableSavedValueShowsNoMarker() {
    let p = tabTitleModel(tabTitleFontFamily: "存在しないファミリ名")
    p.render.selected = tabTitleFontRow
    p.render.onActivate()
    XCTAssertEqual(
      p.render.rows.map(\.label), ["  既定（システム等幅）", "  Helvetica", "  Menlo"],
      "● はどの行にも出ない")
    XCTAssertEqual(p.render.selected, 0)
  }

}
