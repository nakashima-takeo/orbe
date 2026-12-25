import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {
  private var fontRow: Int { rootRow(.fontFamily) }

  private func moveToFontRow(_ p: SettingsPaletteModel) {
    p.render.selected = fontRow
  }

  private var defaultFontLabel: String {
    LocalizationStore(language: .ja).format(
      .settingsDefaultFont, SettingsRegistry.defaultFontFamily)
  }

  func testFontFilterAndApply() {
    let p = model(fontNames: ["Menlo", "Monaco", "SF Mono"])
    moveToFontRow(p)
    p.render.onActivate()
    p.render.query = "mona"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.map(\.label), ["  Monaco"])
    let applied = captureApply(p)
    p.render.onActivate()
    XCTAssertEqual(applied()?.fontFamily, "Monaco")
    XCTAssertTrue(p.render.rows[fontRow].label.contains("Monaco"), "root へ戻りフォント行が更新される")
  }

  func testFontDrillInWithRightArrowCaseInsensitive() {
    let p = model(fontNames: ["Menlo", "SF Mono"])
    moveToFontRow(p)
    _ = p.render.onRight()
    XCTAssertEqual(p.render.breadcrumb, "‹ フォント")
    p.render.query = "SF"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.map(\.label), ["  SF Mono"], "大小無視で絞り込む")
  }

  func testFontEmptyStateInfoRowAndNoApply() {
    let p = model(fontNames: [])
    moveToFontRow(p)
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.count, 1)
    XCTAssertFalse(p.render.rows[0].enabled, "列挙不能なら情報行を 1 つ（空状態）")
    let applied = captureApply(p)
    p.render.onActivate()
    XCTAssertNil(applied())
  }

  func testFontFilterNoMatchShowsInfoRowAndNoApply() {
    let p = model(fontNames: ["Menlo", "Monaco"])
    moveToFontRow(p)
    p.render.onActivate()
    p.render.query = "zzz"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.count, 1)
    XCTAssertFalse(p.render.rows[0].enabled, "絞り込み 0 件でも情報行を 1 つ")
    let applied = captureApply(p)
    p.render.onActivate()
    XCTAssertNil(applied())
  }

  func testFontUnsetMarksDefaultRow() {
    let p = model(fontFamily: nil, fontNames: [SettingsRegistry.defaultFontFamily, "Menlo"])
    moveToFontRow(p)
    p.render.onActivate()
    XCTAssertEqual(
      p.render.rows.map(\.label),
      ["● " + defaultFontLabel, "  " + SettingsRegistry.defaultFontFamily, "  Menlo"])
    XCTAssertEqual(p.render.selected, 0, "未設定なら既定行が初期ハイライト")
    XCTAssertTrue(
      p.render.rows[0].label.contains(SettingsRegistry.defaultFontFamily), "既定の実フォント名が読める")
  }

  func testFontSetMarksNameRow() {
    let p = model(fontFamily: "Menlo", fontNames: ["Menlo", "Monaco"])
    moveToFontRow(p)
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.map(\.label), ["  " + defaultFontLabel, "● Menlo", "  Monaco"])
    XCTAssertEqual(p.render.selected, 1, "現在値 Menlo の行が初期ハイライト（先頭の既定行でない）")
    let applied = captureApply(p)
    p.render.onActivate()
    XCTAssertEqual(applied()?.fontFamily, "Menlo", "↵ の着地点はハイライト行＝現在値")
  }

  func testFontMarkerFollowsCurrentValueWhileFiltering() {
    let p = model(fontFamily: "Menlo", fontNames: ["Menlo", "Monaco"])
    moveToFontRow(p)
    p.render.onActivate()
    p.render.query = "o"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.map(\.label), ["● Menlo", "  Monaco"], "解除行が消えた分 offset=0")
  }

  func testFontNoMarkerWhenCurrentValueFilteredOut() {
    let p = model(fontFamily: "Menlo", fontNames: ["Menlo", "Monaco"])
    moveToFontRow(p)
    p.render.onActivate()
    p.render.query = "mona"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.map(\.label), ["  Monaco"], "現在値が消えたので ● は出ない")
  }

  func testFontResetRowLabelFollowsScopeLandingValue() {
    let p = model(
      fontFamily: "Menlo", fontNames: ["Menlo", "Monaco"], scope: .workspace)
    p.render.selected = fontRow
    p.render.onActivate()
    XCTAssertEqual(
      p.render.rows.map(\.label), ["  グローバルを継承（Menlo）", "● Menlo", "  Monaco"],
      "解除行は継承先の global 値を出す（既定フォント名ではない）")
    let applied = captureApply(p)
    p.render.selected = 0
    p.render.onActivate()
    XCTAssertNil(applied()?.fontFamily, "上書きを解除（＝ラベルどおり global の Menlo へ着地）")
  }

  func testFontResetRowLabelInWorkspaceWithUnsetGlobal() {
    let p = model(fontFamily: nil, fontNames: ["Menlo"], scope: .workspace)
    p.render.selected = fontRow
    p.render.onActivate()
    XCTAssertEqual(p.render.rows[0].label, "● グローバルを継承（\(SettingsRegistry.defaultFontFamily)）")
    XCTAssertEqual(p.render.selected, 0, "未設定なら解除行が現在値")
  }

  func testFontDefaultRowAppliesNilAndReturnsToRoot() {
    let p = model(fontFamily: "Menlo", fontNames: ["Menlo", "Monaco"])
    moveToFontRow(p)
    p.render.onActivate()
    p.render.onUp()
    var appliedFamily: String? = "SENTINEL"
    p.onApply = { change, _ in
      var layer = SettingsLayer()
      layer[SettingKeys.fontFamily] = "SENTINEL"
      layer.apply(change)
      appliedFamily = layer[SettingKeys.fontFamily]
    }
    p.render.onActivate()
    XCTAssertNil(appliedFamily, "fontFamily=nil を適用（gui.conf から font-family 行が消える）")
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
    XCTAssertTrue(p.render.rows[fontRow].label.contains(defaultFontLabel), "フォント表示は既定（実フォント名）へ戻る")
  }

}
