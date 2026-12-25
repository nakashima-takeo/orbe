import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {

  func testRootHasFilterFieldAndShowsAllRowsWhenEmpty() {
    let p = model()
    XCTAssertTrue(p.render.fieldVisible, "root に絞り込み入力欄が出る")
    XCTAssertTrue(p.render.fieldIsFilter, "filter 入力欄＝← を onLeft（行操作）へ回す")
    XCTAssertEqual(
      p.render.rows.count, 26, "クエリ空なら全行（スコープ＋5 見出し＋17 設定＋起動コマンド＋ハーネスのフォールバック＋言語）")
    XCTAssertEqual(p.render.selected, rootRow(.fontSize), "初期選択は先頭設定行のフォントサイズ")
  }

  func testRootFilterNarrowsToMatchingLabels() {
    let p = model()
    p.render.query = "背景"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.count, 3)
    XCTAssertTrue(p.render.rows[0].sectionHeader)
    XCTAssertEqual(p.render.selected, 1, "先頭の有効一致行へ着地")
    XCTAssertTrue(
      p.render.rows.dropFirst().allSatisfy { $0.label.contains("背景") },
      "背景の不透明度 / 背景のブラーだけ残る")
  }

  func testClearingQueryRestoresAllRows() {
    let p = model()
    p.render.query = "背景"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.count, 3)
    p.render.query = ""
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.count, 26, "クエリを消すと全行へ戻る")
    XCTAssertEqual(p.render.selected, 0, "クエリ消去後はスコープ行へ戻る")
  }

  func testFilteredRightArrowActsOnVisibleRow() {
    let p = model(backgroundOpacity: 90)
    let applied = captureApply(p)
    p.render.query = "背景の不透明度"
    p.render.onQueryChange()
    _ = p.render.onRight()
    XCTAssertEqual(applied()?.backgroundOpacity, 91)
    XCTAssertTrue(p.render.rows[1].label.contains("91%"))
  }

  func testFilteredLeftArrowActsOnVisibleRow() {
    let p = model(backgroundOpacity: 90)
    let applied = captureApply(p)
    p.render.query = "背景の不透明度"
    p.render.onQueryChange()
    p.render.onLeft()
    XCTAssertEqual(applied()?.backgroundOpacity, 89)
    XCTAssertTrue(p.render.rows[1].label.contains("89%"))
  }

  func testFilteredDrillInAndReturnRestoresSameSettingRow() {
    let p = model()
    let themeIdx = rootRow(.theme)
    p.render.query = "テーマ"
    p.render.onQueryChange()
    p.render.onActivate()
    p.render.onLeft()
    XCTAssertEqual(p.render.query, "", "戻ると絞り込みは消える")
    XCTAssertEqual(p.render.rows.count, 26, "全行へ戻る")
    XCTAssertEqual(p.render.selected, themeIdx, "潜ったテーマ行へ選択を復元（スコープ行 0 でない）")
    XCTAssertTrue(p.render.rows[themeIdx].label.contains("テーマ"))
  }

  func testRootFilterNoMatchShowsInfoRowAndNoApply() {
    let p = model()
    let applied = captureApply(p)
    p.render.query = "zzz"
    p.render.onQueryChange()
    XCTAssertEqual(p.render.rows.count, 1)
    XCTAssertFalse(p.render.rows[0].enabled, "0 件は選択・実行対象にしない情報行")
    XCTAssertEqual(p.render.rows[0].label, "一致する設定がありません")
    p.render.onActivate()
    XCTAssertNil(applied())
  }

  func testFilteredDeleteClearsVisibleRowOverride() {
    let p = model(fontSize: 12)
    p.render.selected = 0
    p.render.onActivate()
    p.render.selected = rootRow(.fontSize)
    _ = p.render.onRight()
    var last: (SettingChange, SettingsScope)?
    p.onApply = { last = ($0, $1) }
    p.render.query = "フォントサイズ"
    p.render.onQueryChange()
    p.render.onDelete()
    XCTAssertEqual(last?.0, SettingChange(id: .fontSize, value: nil))
    XCTAssertEqual(last?.1, .workspace)
    XCTAssertEqual(p.render.rows[1].detail, "（継承）", "解除後は global 継承表示")
  }
}
