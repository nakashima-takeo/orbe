import OrbeSound
import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteSoundTests {
  func drillIntoCustom(_ p: SettingsPaletteModel) {
    drillIn(p)
    p.render.selected = customRow
    _ = p.render.onRight()
  }

  func stubPicker(_ p: SettingsPaletteModel, returns url: URL?) -> () -> Int {
    var calls = 0
    p.pickSoundFile = {
      calls += 1
      return url
    }
    return { calls }
  }

  func testCustomRowDetailShowsTheEffectiveDoneSourceName() {
    let unset = model()
    drillIn(unset)
    XCTAssertEqual(unset.render.rows[customRow].detail, "未設定")

    let configured = model(customDone: source("a.wav", "chime.mp3"))
    drillIn(configured)
    XCTAssertEqual(configured.render.rows[customRow].detail, "chime.mp3")
  }

  func testCustomRowCarriesTheMarkerWhenSelected() {
    let p = model(sound: .custom, customDone: source("a.wav", "chime.mp3"))
    drillIn(p)
    XCTAssertEqual(p.render.rows[customRow].label, "● カスタム")
    XCTAssertEqual(p.render.selected, customRow)
    XCTAssertEqual(p.render.rows.filter { $0.label.hasPrefix("● ") }.count, 1)

    let off = model(sound: .custom, enabled: false, customDone: source("a.wav", "chime.mp3"))
    drillIn(off)
    XCTAssertEqual(off.render.rows[0].label, "● なし（オフ）")
  }

  func testCustomRowPreviewsTheResolvedSource() {
    let p = model(customDone: source("done.wav", "done.mp3"))
    let previews = capturePreviews(p)
    let changes = captureChanges(p)
    drillIn(p)
    p.render.selected = customRow
    XCTAssertEqual(previews().last?.source, .imported(file: "done.wav"))
    XCTAssertEqual(previews().last?.event, .done)
    _ = p.render.onTab()
    XCTAssertEqual(previews().last?.source, .imported(file: "done.wav"), "トグル on なら完了の音源")
    XCTAssertEqual(previews().last?.event, .waiting)
    XCTAssertTrue(changes().isEmpty, "試聴は設定を書かない")
  }

  func testCustomRowPreviewFollowsTheWaitingSourceWhenToggleOff() {
    let p = model(
      customDone: source("done.wav", "d.mp3"), customWaiting: source("waiting.wav", "w.mp3"),
      waitingSameAsDone: false)
    let previews = capturePreviews(p)
    drillIn(p)
    p.render.selected = customRow
    _ = p.render.onTab()
    XCTAssertEqual(previews().last?.source, .imported(file: "waiting.wav"))
  }

  func testCustomRowIndicatorUsesTheImportedDuration() {
    let p = model(customDone: source("done.wav", "d.mp3", duration: 4.25))
    var delays: [TimeInterval] = []
    p.schedulePreviewEnd = { delay, _ in delays.append(delay) }
    drillIn(p)
    p.render.selected = customRow
    XCTAssertEqual(delays.last, 4.25)
  }

  func testCustomRowEnterConfirmsWhenOnlyWaitingIsImported() {
    let p = model(customWaiting: source("waiting.wav", "w.mp3"), waitingSameAsDone: false)
    let previews = capturePreviews(p)
    drillIn(p)
    let changes = captureChanges(p)
    p.render.selected = customRow
    XCTAssertEqual(previews().last?.source, .synth(NotificationSound.default), "完了は未設定")
    XCTAssertEqual(previews().last?.event, .done)
    p.render.onActivate()
    XCTAssertEqual(changes().map(\.id), [.notificationSound])
    XCTAssertEqual(changes().first?.value, .string("custom"))
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
  }

  func testCustomRowIsSilentWhenTheToggleHidesTheOnlyImport() {
    let p = model(customWaiting: source("waiting.wav", "w.mp3"), waitingSameAsDone: true)
    let previews = capturePreviews(p)
    let changes = captureChanges(p)
    drillIn(p)
    p.render.selected = customRow
    XCTAssertNil(previews().last?.source ?? nil, "紋章しか鳴らないなら鳴らさない")
    XCTAssertNil(p.render.rowAccessory, "EQ も出ない")
    p.render.onActivate()
    XCTAssertEqual(p.render.breadcrumb, "‹ カスタム", "確定でなく潜る")
    XCTAssertTrue(changes().isEmpty)
  }

  func testCustomRowEnterConfirmsWhenConfigured() {
    let p = model(sound: .preset(.glass), enabled: false, customDone: source("a.wav", "chime.mp3"))
    drillIn(p)
    let changes = captureChanges(p)
    p.render.selected = customRow
    p.render.onActivate()
    XCTAssertEqual(changes().map(\.id), [.notificationSound, .notificationSoundEnabled])
    XCTAssertEqual(changes().first?.value, .string("custom"))
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
    XCTAssertTrue(p.render.rows[soundRow].label.contains("カスタム"))
  }

  func testRightArrowOnlyDrillsFromTheCustomRow() {
    let p = model(customDone: source("a.wav", "chime.mp3"))
    drillIn(p)
    p.render.selected = 3
    XCTAssertFalse(p.render.onRight())
    XCTAssertEqual(p.render.breadcrumb, "‹ 通知音", "案の行では潜らない")
    p.render.selected = customRow
    XCTAssertTrue(p.render.onRight())
    XCTAssertEqual(p.render.breadcrumb, "‹ カスタム")
  }

  func testReturningFromCustomRestoresTheCustomRow() {
    let p = model()
    drillIn(p)
    p.render.selected = customRow
    _ = p.render.onRight()
    p.render.onLeft()
    XCTAssertEqual(p.render.breadcrumb, "‹ 通知音", "root でなく通知音サブへ 1 段戻る")
    XCTAssertEqual(p.render.selected, customRow)
    _ = p.render.onRight()
    p.render.onEscape()
    XCTAssertEqual(p.render.breadcrumb, "‹ 通知音")
    XCTAssertEqual(p.render.selected, customRow)
  }
}
