import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {

  private var emojiFontRow: Int { rootRow(.emojiFont) }

  func testEmojiFontDrillInShowsTwoRowsWithDefaultMarked() {
    let p = model()
    p.render.selected = emojiFontRow
    p.render.onActivate()
    XCTAssertEqual(p.render.breadcrumb, "‹ 絵文字フォント")
    XCTAssertEqual(p.render.rows.map(\.label), ["● Noto（同梱）", "  Apple（システム）"])
    XCTAssertEqual(p.render.selected, 0, "実効既定 noto の行が初期ハイライト")
    XCTAssertFalse(p.render.fieldVisible, "入力欄なし（theme 型）")
  }

  func testEmojiFontApplyApple() {
    let p = model()
    p.render.selected = emojiFontRow
    p.render.onActivate()
    let applied = captureApply(p)
    p.render.onDown()
    p.render.onActivate()
    XCTAssertEqual(applied()?[SettingKeys.emojiFont], .apple)
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
    XCTAssertEqual(p.render.selected, emojiFontRow, "潜った絵文字フォント行へ選択を復元")
    XCTAssertTrue(p.render.rows[emojiFontRow].label.contains("Apple（システム）"))
  }

  func testEmojiFontSetMarksAppleRow() {
    var global = SettingsLayer()
    global[SettingKeys.emojiFont] = EmojiFontMode.apple
    let p = SettingsPaletteModel(
      values: ScopedSettingsValues(global: global), fontNames: [], agents: [],
      localization: LocalizationStore(language: .ja))
    p.render.selected = emojiFontRow
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.map(\.label), ["  Noto（同梱）", "● Apple（システム）"])
    XCTAssertEqual(p.render.selected, 1)
  }

}
