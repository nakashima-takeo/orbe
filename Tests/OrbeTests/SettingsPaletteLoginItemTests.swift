import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteLoginItemTests: OrbeTestCase {
  private func makePalette(_ backend: FakeLoginItemBackend?) -> SettingsPaletteModel {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer(), override: SettingsLayer()),
      fontNames: [], agents: [], localization: LocalizationStore(language: .ja),
      update: UpdateState(currentVersion: "0.1.0"),
      loginItem: backend.map { LoginItem(backend: $0) })
    if let index = palette.rootRowIndex(for: .loginItem) { palette.render.selected = index }
    return palette
  }

  private func row(_ palette: SettingsPaletteModel) -> PaletteModel.RowItem {
    palette.render.rows[palette.render.selected]
  }

  func testTheRowFollowsUpdatesAndIsAbsentWithoutALoginItem() throws {
    XCTAssertNil(makePalette(nil).rootRowIndex(for: .loginItem))
    let palette = makePalette(FakeLoginItemBackend(status: .off))
    let update = try XCTUnwrap(palette.rootRowIndex(for: .update))
    XCTAssertEqual(palette.rootRowIndex(for: .loginItem), update + 1)
  }

  func testEnterAndArrowsSwitchTheRegistration() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend)
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
    XCTAssertEqual(row(palette).detail, "画面を開かずに起動")

    palette.render.onActivate()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オン")
    palette.render.onLeft()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オン")
    XCTAssertEqual([backend.registerCount, backend.unregisterCount], [2, 1])
  }

  func testARowDisabledInSystemSettingsOpensThem() {
    let backend = FakeLoginItemBackend(status: .disabledInSystemSettings)
    let palette = makePalette(backend)
    XCTAssertEqual(row(palette).label, "ログイン時に起動  システム設定で無効")
    XCTAssertEqual(row(palette).detail, "システム設定の「ログイン項目」で変更できます")

    palette.render.onActivate()
    XCTAssertEqual(backend.openSystemSettingsCount, 1)
    XCTAssertEqual([backend.registerCount, backend.unregisterCount], [0, 0])
  }

  func testAStaleRowIsOnlyCorrected() {
    let backend = FakeLoginItemBackend(status: .on)
    let palette = makePalette(backend)
    backend.status = .off

    palette.render.onActivate()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
    XCTAssertEqual([backend.registerCount, backend.unregisterCount], [0, 0])
  }

  func testAFailedChangeIsShownUntilTheStatusIsReadAgain() {
    let backend = FakeLoginItemBackend(status: .off)
    backend.statusAfterRegister = nil
    let palette = makePalette(backend)

    palette.render.onActivate()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
    XCTAssertEqual(row(palette).detail, "変更できませんでした。システム設定の「ログイン項目」で変更してください")
    XCTAssertTrue(row(palette).failure)
    XCTAssertTrue(row(palette).enabled)

    palette.refreshLoginItem()
    XCTAssertFalse(row(palette).failure)
    XCTAssertEqual(row(palette).detail, "画面を開かずに起動")
  }

  func testNeedingApprovalAfterTheChangeIsNotAFailure() {
    let backend = FakeLoginItemBackend(status: .off)
    backend.statusAfterRegister = .disabledInSystemSettings
    let palette = makePalette(backend)

    palette.render.onActivate()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  システム設定で無効")
    XCTAssertFalse(row(palette).failure)
  }

  func testFilteringDoesNotReadTheStatusAgain() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend)
    backend.status = .on

    palette.render.query = "ログイン時"
    palette.render.onQueryChange()
    XCTAssertEqual(palette.render.rows.last?.label, "ログイン時に起動  オフ")
    palette.refreshLoginItem()
    XCTAssertEqual(palette.render.rows.last?.label, "ログイン時に起動  オン")
    XCTAssertEqual(palette.render.rows.count, 2)
  }

  func testRefreshingInASubpaletteLeavesItOpen() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend)
    palette.drillIntoLanguage()
    let rows = palette.render.rows.count
    backend.status = .on

    palette.refreshLoginItem()
    XCTAssertEqual(palette.render.rows.count, rows)
    palette.returnToRoot()
    let index = palette.rootRowIndex(for: .loginItem) ?? 0
    XCTAssertEqual(palette.render.rows[index].label, "ログイン時に起動  オン")
  }
}
