import Foundation
import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteApprovalPolicyTests: OrbeTestCase {
  private func makePalette(
    scope: SettingsScope = .global,
    global: SettingsLayer = SettingsLayer(),
    override: SettingsLayer = SettingsLayer()
  ) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, global: global, override: override),
      fontNames: ["Menlo"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      hasResolvedCatalog: true
    )
  }

  func testRootSubpaletteScopesOverrideClearAndReturnSelection() throws {
    let palette = makePalette()
    var applied: [(SettingChange, SettingsScope)] = []
    palette.onApply = { applied.append(($0, $1)) }

    let rowIdx = try XCTUnwrap(palette.rootRowIndex(for: .harnessApprovalPolicy))
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("Auto"), "未設定時の既定表示は Auto")

    palette.render.selected = rowIdx
    palette.render.onActivate()
    XCTAssertFalse(palette.render.fieldVisible, "固定 3 行サブパレットに検索欄は出さない")
    XCTAssertEqual(palette.render.rows.map(\.label), ["  Ask", "● Auto", "  Allow all"])
    XCTAssertEqual(palette.render.selected, 1)

    palette.render.selected = 0
    palette.render.onActivate()
    XCTAssertEqual(applied.last?.0, SettingChange(SettingKeys.harnessApprovalPolicy, .ask))
    XCTAssertEqual(applied.last?.1, .global)
    XCTAssertEqual(palette.render.selected, rowIdx, "確定後は root の該当行へ復元する")
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("Ask"))

    verifyWorkspaceOverrideAndClear(palette: palette, rowIdx: rowIdx, lastApplied: { applied.last })
    verifyFilterDrillAndBackNavigation(palette: palette, rowIdx: rowIdx)
  }

  private func verifyWorkspaceOverrideAndClear(
    palette: SettingsPaletteModel,
    rowIdx: Int,
    lastApplied: () -> (SettingChange, SettingsScope)?
  ) {
    palette.render.selected = 0
    palette.render.onActivate()
    XCTAssertTrue(palette.render.rows[rowIdx].inherited, "WS 未上書きは global を継承する")

    palette.render.selected = rowIdx
    palette.render.onActivate()
    XCTAssertEqual(palette.render.rows.map(\.label), ["● Ask", "  Auto", "  Allow all"])
    XCTAssertEqual(palette.render.selected, 0)

    palette.render.selected = 2
    palette.render.onActivate()
    XCTAssertEqual(lastApplied()?.0, SettingChange(SettingKeys.harnessApprovalPolicy, .never))
    XCTAssertEqual(lastApplied()?.1, .workspace)
    XCTAssertFalse(palette.render.rows[rowIdx].inherited)
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("Allow all"))

    palette.render.selected = 0
    palette.render.onActivate()
    XCTAssertEqual(palette.render.rows[rowIdx].detail, "（この WS では Allow all）")
    palette.render.onActivate()

    palette.render.selected = rowIdx
    palette.render.onDelete()
    XCTAssertEqual(lastApplied()?.0, SettingChange(SettingKeys.harnessApprovalPolicy, nil))
    XCTAssertEqual(lastApplied()?.1, .workspace)
    XCTAssertTrue(palette.render.rows[rowIdx].inherited)
    XCTAssertTrue(palette.render.rows[rowIdx].label.contains("Ask"))
  }

  private func verifyFilterDrillAndBackNavigation(palette: SettingsPaletteModel, rowIdx: Int) {
    palette.render.selected = 0
    palette.render.onActivate()
    palette.render.query = "承認ポリシー"
    palette.render.onQueryChange()
    palette.render.onActivate()
    palette.render.onLeft()
    XCTAssertEqual(palette.render.query, "", "サブパレットから ← で戻ると絞り込みクエリを消去する")
    XCTAssertEqual(palette.render.selected, rowIdx, "← 戻り時は該当行へ選択復元する")

    palette.render.onActivate()
    XCTAssertEqual(palette.render.selected, 0, "現設定 Ask に初期選択を置く")
    palette.render.onEscape()
    XCTAssertEqual(palette.render.selected, rowIdx, "Esc 戻り時も該当行へ選択復元する")
  }
}
