import OrbeSound
import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteSoundTests: OrbeTestCase {
  var soundRow: Int { model().rootRowIndex(for: .notificationSound)! }
  var volumeRow: Int { model().rootRowIndex(for: .notificationSoundVolume)! }

  let customRow = 13

  func model(
    sound: AgentSoundChoice? = nil, volume: Int? = nil, enabled: Bool? = nil,
    customDone: CustomSoundSource? = nil, customWaiting: CustomSoundSource? = nil,
    waitingSameAsDone: Bool? = nil, scope: SettingsScope = .global,
    override: SettingsLayer = SettingsLayer()
  ) -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.notificationSound] = sound
    global[SettingKeys.notificationSoundVolume] = volume
    global[SettingKeys.notificationSoundEnabled] = enabled
    global[SettingKeys.notificationSoundCustomDone] = customDone
    global[SettingKeys.notificationSoundCustomWaiting] = customWaiting
    global[SettingKeys.notificationSoundCustomWaitingSameAsDone] = waitingSameAsDone
    return SettingsPaletteModel(
      values: ScopedSettingsValues(scope: scope, global: global, override: override),
      fontNames: [], agents: ["claude"], localization: LocalizationStore(language: .ja))
  }

  func source(_ file: String, _ name: String, duration: Double = 1.5) -> CustomSoundSource {
    CustomSoundSource(file: file, name: name, duration: duration)
  }

  func captureChanges(_ p: SettingsPaletteModel) -> () -> [SettingChange] {
    var changes: [SettingChange] = []
    p.onApply = { change, _ in changes.append(change) }
    return { changes }
  }

  struct Preview: Equatable {
    let source: ResolvedSource?
    let event: AgentSoundEvent
    let volume: Int

    static func synth(_ family: NotificationSound, event: AgentSoundEvent, volume: Int) -> Preview {
      Preview(source: .synth(family), event: event, volume: volume)
    }
  }

  func capturePreviews(_ p: SettingsPaletteModel) -> () -> [Preview] {
    var previews: [Preview] = []
    p.onPreviewSound = { source, event, volume in
      previews.append(Preview(source: source, event: event, volume: volume))
    }
    return { previews }
  }

  func drillIn(_ p: SettingsPaletteModel) {
    p.render.selected = soundRow
    p.render.onActivate()
  }

  func testRootShowsThreeRowsWithDefaults() {
    let p = model()
    XCTAssertTrue(p.render.rows[soundRow].label.contains("通知音"))
    XCTAssertTrue(
      p.render.rows[soundRow].label.contains(
        LocalizationStore(language: .ja).string(NotificationSound.default.labelKey)))
    XCTAssertTrue(p.render.rows[soundRow].chevron, "drillIn 行")
    XCTAssertTrue(p.render.rows[soundRow + 1].label.contains("音量"))
    XCTAssertTrue(p.render.rows[soundRow + 1].label.contains("90%"))
    XCTAssertFalse(p.render.rows[soundRow + 1].chevron, "stepper 行")
    XCTAssertTrue(p.render.rows[soundRow + 2].label.contains("通知音のオン/オフ"))
    XCTAssertTrue(p.render.rows[soundRow + 2].label.contains("オン"))
    XCTAssertFalse(p.render.rows[soundRow + 2].chevron, "toggle 行")
  }

  func testRootShowsNoneWhenDisabled() {
    let p = model(sound: .preset(.steel), enabled: false)
    XCTAssertTrue(p.render.rows[soundRow].label.contains("なし"))
    XCTAssertFalse(p.render.rows[soundRow].label.contains("鋼"), "保持している案名は出さない")
  }

  func testSubpaletteRowsAndCurrentValue() {
    let p = model(sound: .preset(.wood))
    drillIn(p)
    XCTAssertEqual(p.render.breadcrumb, "‹ 通知音")
    XCTAssertFalse(p.render.fieldVisible, "絞り込み欄は持たない（⇥ が打鍵と衝突しない）")
    XCTAssertEqual(p.render.rows.count, 14)
    XCTAssertEqual(p.render.rows[0].label, "  なし（オフ）")
    XCTAssertEqual(p.render.rows[1].label, "  硝子")
    XCTAssertEqual(p.render.rows[3].label, "● 木肌", "現在値に ●")
    XCTAssertEqual(p.render.rows[12].label, "  深層")
    XCTAssertEqual(p.render.rows[customRow].label, "  カスタム", "末尾がカスタム行")
    XCTAssertTrue(p.render.rows[customRow].chevron, "1 段深い（設定サブへ潜れる）")
    XCTAssertEqual(p.render.selected, 3, "現在値の行が初期ハイライト")
    XCTAssertEqual(p.render.rows.filter { $0.label.hasPrefix("● ") }.count, 1, "● はちょうど 1 つ")
  }

  func testSegmentsShowPreviewTargetAndCaptionExplainsPreview() {
    let p = model()
    drillIn(p)
    XCTAssertEqual(p.render.segments.map(\.label), ["完了", "入力待ち"])
    XCTAssertEqual(p.render.segments.map(\.active), [true, false])
    XCTAssertEqual(p.render.segments.map(\.glyph), [.done, .waiting], "状態の語彙をグリフでも出す")
    XCTAssertFalse(p.render.caption.isEmpty, "鳴る条件はリスト直上の一文で言い切る")
    XCTAssertTrue(p.render.hint.contains("↑↓"))
    XCTAssertTrue(p.render.hint.contains("⇥"))
  }

  func testSegmentsClearedOnReturn() {
    let p = model()
    drillIn(p)
    p.render.onLeft()
    XCTAssertTrue(p.render.segments.isEmpty)
    XCTAssertTrue(p.render.caption.isEmpty)
  }

  func testEntryIsSilentAndMovementPreviews() {
    let p = model(sound: .preset(.glass))
    let previews = capturePreviews(p)
    drillIn(p)
    XCTAssertTrue(previews().isEmpty, "入場では鳴らさない")
    p.render.onDown()
    XCTAssertEqual(previews().count, 1)
    XCTAssertEqual(previews().last?.source, .synth(.pulse))
    XCTAssertEqual(previews().last?.event, .done, "入場時の試聴対象は完了")
  }

  func testOffRowStopsInsteadOfPlaying() {
    let p = model(sound: .preset(.glass))
    let previews = capturePreviews(p)
    drillIn(p)
    p.render.onUp()
    XCTAssertEqual(p.render.selected, 0)
    XCTAssertEqual(previews().count, 1)
    XCTAssertNil(previews().last?.source ?? nil, "鳴らさず止めるだけ")
  }

  func testHoverPreviews() {
    let p = model(sound: .preset(.glass))
    let previews = capturePreviews(p)
    drillIn(p)
    p.render.inputModality = .pointer
    p.render.hoverSelect(5)
    XCTAssertEqual(previews().last?.source, .synth(NotificationSound.allCases[4]))
  }

  func testMovementDoesNotAssign() {
    let p = model(sound: .preset(.glass))
    let changes = captureChanges(p)
    drillIn(p)
    for _ in 0..<12 { p.render.onDown() }
    p.render.onLeft()
    XCTAssertTrue(changes().isEmpty, "移動と戻りは値を書かない")
    XCTAssertTrue(p.render.rows[soundRow].label.contains("硝子"), "root の表示も元のまま")
    XCTAssertEqual(p.render.selected, soundRow, "潜った行へ選択を復元")
  }

  func testTabFlipsPreviewTargetAndReplaysCurrentRow() {
    let p = model(sound: .preset(.wood))
    let previews = capturePreviews(p)
    let changes = captureChanges(p)
    drillIn(p)
    XCTAssertTrue(p.render.onTab())
    XCTAssertEqual(p.render.segments.map(\.active), [false, true])
    XCTAssertEqual(previews().count, 1)
    XCTAssertEqual(previews().last?.source, .synth(.wood), "今いる行を鳴らし直す")
    XCTAssertEqual(previews().last?.event, .waiting)
    p.render.onDown()
    XCTAssertEqual(previews().last?.event, .waiting)
    XCTAssertTrue(p.render.onTab())
    XCTAssertEqual(previews().last?.event, .done, "もう一度 ⇥ で完了へ戻る")
    XCTAssertTrue(changes().isEmpty, "⇥ は設定を書かない")
  }

  func testPreviewTargetResetsOnReentry() {
    let p = model()
    drillIn(p)
    _ = p.render.onTab()
    XCTAssertEqual(p.previewEvent, .waiting)
    p.render.onEscape()
    drillIn(p)
    XCTAssertEqual(p.previewEvent, .done)
    XCTAssertEqual(p.render.segments.map(\.active), [true, false])
  }

  func testTabIsNotConsumedOutsideNotificationSound() {
    let p = model()
    XCTAssertFalse(p.render.onTab())
  }

  func testSegmentTapFlipsPreviewTargetLikeTab() {
    let p = model(sound: .preset(.wood))
    let previews = capturePreviews(p)
    let changes = captureChanges(p)
    drillIn(p)
    p.render.onTapSegment(1)
    XCTAssertEqual(p.previewEvent, .waiting)
    XCTAssertEqual(p.render.segments.map(\.active), [false, true])
    XCTAssertEqual(previews().last?.source, .synth(.wood), "今いる行を鳴らし直す")
    XCTAssertEqual(previews().last?.event, .waiting)
    XCTAssertTrue(changes().isEmpty, "クリックは設定を書かない")
  }

  func testSegmentTapOnActiveTargetReplays() {
    let p = model(sound: .preset(.wood))
    let previews = capturePreviews(p)
    drillIn(p)
    p.render.onTapSegment(0)
    p.render.onTapSegment(0)
    XCTAssertEqual(previews().count, 2)
    XCTAssertEqual(previews().last?.event, .done)
  }

  func testSegmentTapOutOfRangeIsIgnored() {
    let p = model()
    let previews = capturePreviews(p)
    drillIn(p)
    p.render.onTapSegment(2)
    XCTAssertTrue(previews().isEmpty)
  }

  func testApplyFamily() {
    let p = model(sound: .preset(.glass))
    drillIn(p)
    let changes = captureChanges(p)
    p.render.onDown()
    p.render.onActivate()
    XCTAssertEqual(changes().count, 1, "オンのままなら書くのは案 1 件だけ")
    XCTAssertEqual(changes().first?.id, .notificationSound)
    XCTAssertEqual(changes().first?.value, .string("pulse"))
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
    XCTAssertTrue(p.render.rows[soundRow].label.contains("電紫"))
  }

  func testApplyFamilyWhileDisabledAlsoEnables() {
    let p = model(sound: .preset(.glass), enabled: false)
    drillIn(p)
    let changes = captureChanges(p)
    p.render.selected = 4
    p.render.onActivate()
    XCTAssertEqual(changes().map(\.id), [.notificationSound, .notificationSoundEnabled])
    XCTAssertEqual(changes().last?.value, .bool(true))
    XCTAssertTrue(p.render.rows[soundRow].label.contains("気配"))
    XCTAssertTrue(p.render.rows[soundRow + 2].label.contains("オン"))
  }

  func testApplyOffKeepsFamily() {
    let p = model(sound: .preset(.steel))
    drillIn(p)
    let changes = captureChanges(p)
    p.render.selected = 0
    p.render.onActivate()
    XCTAssertEqual(changes().map(\.id), [.notificationSoundEnabled])
    XCTAssertEqual(changes().first?.value, .bool(false))
    XCTAssertTrue(p.render.rows[soundRow].label.contains("なし"))
    drillIn(p)
    XCTAssertEqual(p.render.rows[0].label, "● なし（オフ）")
    p.render.selected = 9
    p.render.onActivate()
    XCTAssertTrue(p.render.rows[soundRow].label.contains("鋼"))
  }
}
