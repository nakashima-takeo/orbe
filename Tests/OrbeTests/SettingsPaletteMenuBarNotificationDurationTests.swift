import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {
  private var durationRow: Int { rootRow(.menuBarNotificationDuration) }

  func testMenuBarNotificationDurationRowAppearsWithDefault() {
    let p = model()
    XCTAssertTrue(p.render.rows[durationRow].label.contains("メニューバー通知の表示時間"))
    XCTAssertTrue(p.render.rows[durationRow].label.contains("40秒"), "未設定なら既定 40 秒を単位つきで表示")
    XCTAssertFalse(p.render.rows[durationRow].chevron, "stepper 行は chevron を持たない")
  }

  func testMenuBarNotificationDurationRowSeparatesTheUnitInEnglish() {
    let p = model(menuBarNotificationDuration: 40, language: .en)
    XCTAssertTrue(p.render.rows[durationRow].label.contains("Menu Bar Notification Duration"))
    XCTAssertTrue(p.render.rows[durationRow].label.contains("40 s"), "英語は数と単位の間を空ける")
  }

}
