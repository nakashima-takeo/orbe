import Foundation
import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteUpdateTests: OrbeTestCase {

  private func makePalette(update: UpdateState?) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer(), override: SettingsLayer()),
      fontNames: [], agents: [], localization: LocalizationStore(language: .ja), update: update)
  }

  func testRootRowAbsentWithoutUpdateState() {
    let palette = makePalette(update: nil)
    XCTAssertFalse(palette.render.rows.contains { $0.label.hasPrefix("アップデート") })
  }

  func testRootRowPresentAndDrillIn() {
    let update = UpdateState(currentVersion: "0.1.0")
    let palette = makePalette(update: update)
    guard let row = palette.render.rows.lastIndex(where: { $0.label.hasPrefix("アップデート") })
    else {
      return XCTFail("root にアップデート行が無い")
    }
    XCTAssertTrue(palette.render.rows[row].label.contains("v0.1.0"), "root 行は現在バージョンを名乗る")

    palette.render.selected = row
    palette.activate()
    XCTAssertEqual(palette.render.breadcrumb, "‹ アップデート")
    XCTAssertEqual(palette.render.rows.count, 6, "状態カード・バージョン・トグル3種・今すぐ確認")
    XCTAssertFalse(palette.render.rows[1].enabled, "バージョン行は情報行")
  }

  func testToggleRowsFlipStateAndCheckNowFires() {
    let update = UpdateState(currentVersion: "0.1.0")
    var checked = 0
    update.onCheckNow = { checked += 1 }
    let palette = makePalette(update: update)
    palette.drillIntoUpdate()

    palette.render.selected = 2
    palette.activate()
    XCTAssertFalse(update.autoCheck)
    palette.activate()
    XCTAssertTrue(update.autoCheck)

    palette.render.selected = 4
    palette.activate()
    XCTAssertFalse(update.autoInstallOnQuit)

    palette.render.selected = 5
    palette.activate()
    XCTAssertEqual(checked, 1)
  }

  func testCheckNowDoesNotFireWhileCheckUnavailable() {
    let update = UpdateState(currentVersion: "0.1.0")
    var checked = 0
    update.onCheckNow = { checked += 1 }
    update.setCheckAvailability(.busy)
    let palette = makePalette(update: update)
    palette.drillIntoUpdate()

    palette.render.selected = 5
    palette.activate()
    XCTAssertEqual(checked, 0)

    update.setCheckAvailability(.unavailable)
    palette.activate()
    XCTAssertEqual(checked, 0, "updater が動いていないときも走らない")

    update.setCheckAvailability(.available)
    palette.activate()
    XCTAssertEqual(checked, 1, "受け付けられるようになれば走る")
  }

  func testFailedCardRetryFollowsCheckAvailability() {
    let update = UpdateState(currentVersion: "0.1.0")
    var checked = 0
    update.onCheckNow = { checked += 1 }
    update.fail(message: "offline")
    let palette = makePalette(update: update)
    palette.drillIntoUpdate()
    palette.render.selected = 0

    update.setCheckAvailability(.busy)
    palette.activate()
    XCTAssertEqual(checked, 0, "セッション進行中は再試行も走らない")

    update.setCheckAvailability(.unavailable)
    palette.activate()
    XCTAssertEqual(checked, 0, "updater が動いていないときも走らない")

    update.setCheckAvailability(.available)
    palette.activate()
    XCTAssertEqual(checked, 1)
  }

  func testCheckNowRowAppearanceNeverClaimsCheckingWhenUnavailable() {
    let update = UpdateState(currentVersion: "0.1.0")
    XCTAssertEqual(UpdateCheckNowAppearance.resolve(update), .actionable)

    update.setCheckAvailability(.unavailable)
    XCTAssertEqual(
      UpdateCheckNowAppearance.resolve(update), .dimmed, "未起動は減光のみ（確認中を名乗らない）")

    update.setCheckAvailability(.busy)
    XCTAssertEqual(UpdateCheckNowAppearance.resolve(update), .checking)

    update.beginDownload(version: "0.2.0")
    XCTAssertEqual(UpdateCheckNowAppearance.resolve(update), .dimmed)
    update.markReady(UpdateState.ReadyInfo(version: "0.2.0", notes: nil, date: nil, size: 0))
    XCTAssertEqual(UpdateCheckNowAppearance.resolve(update), .dimmed)

    update.beginCheck()
    update.setCheckAvailability(.available)
    XCTAssertEqual(UpdateCheckNowAppearance.resolve(update), .checking)
  }

  func testIdleCardNeverClaimsUpToDate() {
    XCTAssertEqual(UpdateIdleAppearance.resolve(.available), .notChecked)
    XCTAssertEqual(UpdateIdleAppearance.resolve(.busy), .notChecked)
    XCTAssertEqual(UpdateIdleAppearance.resolve(.unavailable), .checkDisabled)
    XCTAssertEqual(
      UpdateIdleAppearance.notChecked.label, .updateStateNotChecked,
      "未確認は「最新です」ではなく「まだ確認していません」を名乗る")
    XCTAssertEqual(
      UpdateIdleAppearance.checkDisabled.label, .updateStateCheckDisabled,
      "確認しないビルドも「最新です」を名乗らない")
  }

  func testStatusRowPrimaryActionByPhase() {
    let update = UpdateState(currentVersion: "0.1.0")
    var restarted = 0
    var checked = 0
    update.onRestartNow = { restarted += 1 }
    update.onCheckNow = { checked += 1 }
    let palette = makePalette(update: update)
    palette.drillIntoUpdate()
    palette.render.selected = 0

    palette.activate()
    XCTAssertEqual(restarted + checked, 0)

    update.fail(message: "offline")
    palette.activate()
    XCTAssertEqual(checked, 1)

    update.markReady(
      UpdateState.ReadyInfo(version: "0.2.0", notes: nil, date: nil, size: 0))
    palette.activate()
    XCTAssertEqual(restarted, 1)
  }
}
