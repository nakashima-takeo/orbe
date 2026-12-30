import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteLoginItemTests: OrbeTestCase {
  private func makePalette(
    _ backend: FakeLoginItemBackend?, readsStatus: Bool = true
  ) -> SettingsPaletteModel {
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer(), override: SettingsLayer()),
      fontNames: [], agents: [], localization: LocalizationStore(language: .ja),
      update: UpdateState(currentVersion: "0.1.0"),
      loginItem: backend.map { LoginItem(backend: $0, queue: $0.queue) })
    if let index = palette.rootRowIndex(for: .loginItem) { palette.render.selected = index }
    if readsStatus {
      palette.loginItem?.refresh()
      backend?.waitForResults()
    }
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

  func testUntilTheStatusIsReadTheRowHasNoValueAndIgnoresKeys() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend, readsStatus: false)
    palette.render.onActivate()
    palette.render.onLeft()
    XCTAssertTrue(palette.render.onRight())
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動")
    XCTAssertEqual([backend.registerCount, backend.unregisterCount], [0, 0])

    palette.loginItem?.refresh()
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
  }

  func testOpeningSettingsReadsTheStatusAgain() throws {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    let controller = WindowController(window: OrbeWindowFake(), terminals: TabTerminalsFake())
    defer { controller.session.finalizeHarnessForTermination() }
    let backend = FakeLoginItemBackend(status: .off)
    controller.loginItem = LoginItem(backend: backend, queue: backend.queue)
    for (status, value) in [(LoginItem.Status.off, "オフ"), (.on, "オン")] {
      backend.status = status
      controller.showSettingsPalette()
      backend.waitForResults()
      let palette = try XCTUnwrap(controller.model.settingsPalette)
      let index = try XCTUnwrap(palette.rootRowIndex(for: .loginItem))
      XCTAssertEqual(palette.render.rows[index].label, "ログイン時に起動  " + value)
      controller.dismissPalette()
    }
  }

  func testMacOSIsNeverAskedOnTheMainThread() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend)
    palette.render.onActivate()
    backend.waitForResults()
    palette.render.onActivate()
    backend.waitForResults()
    XCTAssertEqual([backend.registerCount, backend.unregisterCount], [1, 1])
    XCTAssertEqual(backend.mainThreadRequestCount, 0)
  }

  func testPressingTwiceBeforeTheResultSwitchesOnce() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend)
    palette.render.onActivate()
    palette.render.onActivate()
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オン")
    XCTAssertEqual([backend.registerCount, backend.unregisterCount], [1, 0])
  }

  func testEnterAndArrowsSwitchTheRegistration() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend)
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
    XCTAssertEqual(row(palette).detail, "画面を開かずに起動")

    palette.render.onActivate()
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オン")
    palette.render.onLeft()
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
    XCTAssertTrue(palette.render.onRight())
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オン")
    XCTAssertEqual(
      [backend.registerCount, backend.unregisterCount], [2, 1],
      "testUntilTheStatusIsReadTheRowHasNoValueAndIgnoresKeys・"
        + "testARowDisabledInSystemSettingsOpensThem・testAStaleRowIsOnlyCorrected の対の確認: "
        + "切り替えは、同じ時点で済む。遅れるなら、それらのテストの確認の時点も見直す")
  }

  func testARowDisabledInSystemSettingsOpensThem() {
    let backend = FakeLoginItemBackend(status: .disabledInSystemSettings)
    let palette = makePalette(backend)
    XCTAssertEqual(row(palette).label, "ログイン時に起動  システム設定で無効")
    XCTAssertEqual(row(palette).detail, "システム設定の「ログイン項目」で変更できます")

    palette.render.onActivate()
    backend.waitForResults()
    XCTAssertEqual(backend.openSystemSettingsCount, 1)
    XCTAssertEqual([backend.registerCount, backend.unregisterCount], [0, 0])
  }

  func testAStaleRowIsOnlyCorrected() {
    let backend = FakeLoginItemBackend(status: .on)
    let palette = makePalette(backend)
    backend.status = .off

    palette.render.onActivate()
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
    XCTAssertEqual([backend.registerCount, backend.unregisterCount], [0, 0])
  }

  func testAFailedChangeIsShownUntilTheStatusIsReadAgain() {
    let backend = FakeLoginItemBackend(status: .off)
    backend.statusAfterRegister = nil
    let palette = makePalette(backend)

    palette.render.onActivate()
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  オフ")
    XCTAssertEqual(row(palette).detail, "変更できませんでした。システム設定の「ログイン項目」で変更してください")
    XCTAssertTrue(row(palette).failure)
    XCTAssertTrue(row(palette).enabled)

    palette.loginItem?.refresh()
    backend.waitForResults()
    XCTAssertFalse(row(palette).failure)
    XCTAssertEqual(row(palette).detail, "画面を開かずに起動")
  }

  func testNeedingApprovalAfterTheChangeIsNotAFailure() {
    let backend = FakeLoginItemBackend(status: .off)
    backend.statusAfterRegister = .disabledInSystemSettings
    backend.registerError = CocoaError(.featureUnsupported)
    let palette = makePalette(backend)

    palette.render.onActivate()
    backend.waitForResults()
    XCTAssertEqual(row(palette).label, "ログイン時に起動  システム設定で無効")
    XCTAssertFalse(row(palette).failure)
  }

  func testFilteringDoesNotReadTheStatusAgain() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend)
    backend.status = .on

    palette.render.query = "ログイン時"
    palette.render.onQueryChange()
    backend.waitForResults()
    XCTAssertEqual(palette.render.rows.last?.label, "ログイン時に起動  オフ")
    palette.loginItem?.refresh()
    backend.waitForResults()
    XCTAssertEqual(palette.render.rows.last?.label, "ログイン時に起動  オン")
    XCTAssertEqual(palette.render.rows.count, 2)
  }

  func testRefreshingInASubpaletteLeavesItOpen() {
    let backend = FakeLoginItemBackend(status: .off)
    let palette = makePalette(backend)
    palette.drillIntoLanguage()
    let rows = palette.render.rows.count
    backend.status = .on

    palette.loginItem?.refresh()
    backend.waitForResults()
    XCTAssertEqual(palette.render.rows.count, rows)
    palette.returnToRoot()
    let index = palette.rootRowIndex(for: .loginItem) ?? 0
    XCTAssertEqual(palette.render.rows[index].label, "ログイン時に起動  オン")
  }
}
