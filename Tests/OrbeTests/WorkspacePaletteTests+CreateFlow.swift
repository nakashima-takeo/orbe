import XCTest

@testable import Orbe

extension WorkspacePaletteTests {

  func testExactMatchCreateFlowRowCarriesNoSeed() {
    let p = palette()
    var seed: String??
    var switched: UUID?
    p.onCreateFlow = { seed = $0 }
    p.onSwitch = { switched = $0 }
    p.setItems(items([("default", true), ("api", false)]))
    type(p, "api")
    send(p, enter)
    XCTAssertEqual(switched, Self.ids[1], "完全一致名の Enter は switch")
    send(p, down)
    send(p, enter)
    XCTAssertEqual(seed, .some(nil), "完全同名があるときは名前を引き継がない")
  }

  func testCreateFlowRowLabelCarriesSeedName() {
    let p = palette()
    p.setItems(items([("default", true), ("api", false)]))
    XCTAssertEqual(
      p.render.rows.last?.label, "＋ 新規ワークスペース — パスから作成", "入力が空なら素の文言")
    type(p, "infra")
    XCTAssertEqual(
      p.render.rows.last?.label, "＋ 新規ワークスペース \"infra\" — パスから作成",
      "一致しない入力は行ラベルに現れる")
    XCTAssertEqual(p.render.rows.count, 1, "作成行は 1 本だけ（別行を増やさない）")
  }

  func testRightArrowOnCreateRowDoesNotDrill() {
    let p = palette()
    var seed: String??
    p.onCreateFlow = { seed = $0 }
    p.setItems(items([("default", true)]))
    type(p, "infra")
    send(p, right)
    send(p, enter)
    XCTAssertEqual(seed, "infra", "作成導線行では → で潜らず Enter で作成フォームへ")
  }
}
