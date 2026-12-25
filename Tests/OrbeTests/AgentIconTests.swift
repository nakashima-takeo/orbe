import AppKit
import XCTest

@testable import Orbe

final class AgentIconTests: OrbeTestCase {

  func testCuratedSymbolsExistAndCoverAllKinds() {
    XCTAssertEqual(
      Set(AgentStateIcon.curatedSymbols.keys), Set(AgentStateIcon.Kind.allCases),
      "curated は全 5 状態を網羅する")
    for (kind, names) in AgentStateIcon.curatedSymbols {
      XCTAssertFalse(names.isEmpty, "\(kind) の候補が空でない")
      for name in names {
        XCTAssertNotNil(
          NSImage(systemSymbolName: name, accessibilityDescription: nil),
          "\(name)（\(kind)）は実在する SF Symbol")
      }
    }
  }

  func testEncodeDecodeRoundTrip() {
    let map: [AgentStateIcon.Kind: String] = [.working: "gearshape", .done: "checkmark.seal"]
    XCTAssertEqual(AgentStateIcon.decode(AgentStateIcon.encode(map)), map)
    XCTAssertEqual(AgentStateIcon.decode(nil), [:], "nil は空マップ＝全 Glass")
    XCTAssertEqual(
      AgentStateIcon.decode(["nope": "x", "working": "gearshape"]), [.working: "gearshape"],
      "未知状態キーは捨てる")
  }

  func testSnapshotOnEditPreservesOtherStates() {
    let v = values(scope: .workspace, global: [.working: "gearshape"])
    let change = v.agentStateIconChange(kind: .waiting, symbol: "hourglass")
    XCTAssertEqual(change.id, .agentStateIcons)
    guard case .stringMap(let map)? = change.value else { return XCTFail("agentStateIcons 代入でない") }
    XCTAssertEqual(map, ["working": "gearshape", "waiting": "hourglass"], "working が Glass に戻らない")
  }

  func testEditToGlassRemovesOnlyThatState() {
    let v = values(scope: .global, global: [.working: "gearshape", .done: "checkmark.seal"])
    let change = v.agentStateIconChange(kind: .working, symbol: nil)
    guard case .stringMap(let map)? = change.value else { return XCTFail("agentStateIcons 代入でない") }
    XCTAssertEqual(map, ["done": "checkmark.seal"])
  }

  func testEffSymbolReflectsScope() {
    var override = SettingsLayer()
    override[SettingKeys.agentStateIcons] = ["waiting": "hourglass"]
    let v = values(scope: .workspace, global: [.working: "gearshape"], override: override)
    XCTAssertEqual(v.effSymbol(for: .waiting), "hourglass")
    XCTAssertNil(v.effSymbol(for: .working), "override 非 nil は whole-map 差し替え＝working は Glass")
  }

  @MainActor
  func testTwoStageDrillAndWholeMapApply() {
    let p = paletteModel()
    var applied: (SettingChange, SettingsScope)?
    p.onApply = { applied = ($0, $1) }

    let iconsRow = p.rootRowIndex(for: .agentStateIcons)!
    p.render.selected = iconsRow
    p.render.onActivate()
    XCTAssertEqual(p.render.breadcrumb, "‹ エージェントアイコン")
    XCTAssertEqual(p.render.rows.count, 5, "5 状態一覧")
    XCTAssertNil(p.currentRowIndex, "状態一覧に ● は無い")

    p.render.selected = 0
    p.render.onActivate()
    let working = AgentStateIcon.curatedSymbols[.working] ?? []
    XCTAssertEqual(p.render.breadcrumb, "‹ 実行中")
    XCTAssertEqual(p.render.rows.count, 1 + working.count, "Glass 行＋curated")
    XCTAssertEqual(p.currentRowIndex, 0, "未設定は Glass 行が現在値")
    XCTAssertEqual(p.render.selected, 0)

    p.render.selected = 1
    p.render.onActivate()
    guard case .stringMap(let map)? = applied?.0.value else { return XCTFail("whole-map 代入でない") }
    XCTAssertEqual(map, ["working": working[0]])
    XCTAssertEqual(applied?.1, .global)
    XCTAssertEqual(p.render.breadcrumb, "‹ エージェントアイコン", "確定後は状態一覧へ戻る")
    XCTAssertEqual(p.render.selected, 0, "編集した working 行へ選択復元")
  }

  @MainActor
  func testIconSubpaletteHighlightsCurrentSymbol() {
    let working = AgentStateIcon.curatedSymbols[.working] ?? []
    let p = paletteModel(agentStateIcons: [.working: working[0]])
    p.render.selected = p.rootRowIndex(for: .agentStateIcons)!
    p.render.onActivate()
    p.render.selected = 0
    p.render.onActivate()
    XCTAssertEqual(p.currentRowIndex, 1, "現在の symbol 行（Glass の次）に ●")
    XCTAssertEqual(p.render.selected, 1, "初期ハイライトも同じ行")
    XCTAssertTrue(p.render.rows[1].label.contains("● "))
  }

  @MainActor
  func testBackNavigationIsOneLevelAtATime() {
    let p = paletteModel()
    let iconsRow = p.rootRowIndex(for: .agentStateIcons)!
    p.render.selected = iconsRow
    p.render.onActivate()
    p.render.selected = 1
    p.render.onActivate()
    XCTAssertEqual(p.render.breadcrumb, "‹ 入力待ち")
    p.render.onLeft()
    XCTAssertEqual(p.render.breadcrumb, "‹ エージェントアイコン")
    XCTAssertEqual(p.render.selected, 1, "潜った waiting 状態行へ復元")
    p.render.onEscape()
    XCTAssertNil(p.render.breadcrumb)
    XCTAssertEqual(p.render.selected, iconsRow, "潜った root 行（エージェントアイコン）へ復元")
  }

  private func values(
    scope: SettingsScope, global: [AgentStateIcon.Kind: String],
    override: SettingsLayer = SettingsLayer()
  ) -> ScopedSettingsValues {
    var g = SettingsLayer()
    g[SettingKeys.agentStateIcons] = AgentStateIcon.encode(global)
    return ScopedSettingsValues(scope: scope, global: g, override: override)
  }

  @MainActor
  private func paletteModel(agentStateIcons: [AgentStateIcon.Kind: String] = [:])
    -> SettingsPaletteModel
  {
    var g = SettingsLayer()
    g[SettingKeys.agentStateIcons] = AgentStateIcon.encode(agentStateIcons)
    return SettingsPaletteModel(
      values: ScopedSettingsValues(global: g), fontNames: [], agents: [],
      localization: LocalizationStore(language: .ja))
  }
}
