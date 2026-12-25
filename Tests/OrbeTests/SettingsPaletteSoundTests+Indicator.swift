import OrbeSound
import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteSoundTests {

  private func captureScheduledEnds(_ p: SettingsPaletteModel) -> () -> [() -> Void] {
    var ends: [() -> Void] = []
    p.schedulePreviewEnd = { _, fire in ends.append(fire) }
    return { ends }
  }

  func testOffRowShowsNoIndicator() {
    let p = model(sound: .preset(.glass))
    _ = captureScheduledEnds(p)
    drillIn(p)
    p.render.onDown()
    XCTAssertNotNil(p.render.rowAccessory)
    p.render.selected = 0
    XCTAssertNil(p.render.rowAccessory, "解除行では EQ を出さない")
  }

  func testStaleEndDoesNotClearLaterPreview() {
    let p = model(sound: .preset(.glass))
    let ends = captureScheduledEnds(p)
    drillIn(p)
    p.render.onDown()
    p.render.onDown()
    XCTAssertEqual(ends().count, 2)
    ends()[0]()
    XCTAssertEqual(p.render.rowAccessory?.row, p.render.selected, "最後の試聴の EQ は残る")
  }

  func testIndicatorClearsOnLeavingTheMode() {
    let p = model(sound: .preset(.glass))
    let ends = captureScheduledEnds(p)
    drillIn(p)
    p.render.onDown()
    p.render.onEscape()
    XCTAssertNil(p.render.rowAccessory)
    ends()[0]()
    XCTAssertNil(p.render.rowAccessory)
  }

  func testVolumeStepPreviewsWithTheNewVolume() {
    let p = model(sound: .preset(.glass))
    let previews = capturePreviews(p)
    _ = captureScheduledEnds(p)
    p.render.selected = volumeRow
    _ = p.render.onRight()
    XCTAssertEqual(previews(), [Preview.synth(.glass, event: .done, volume: 95)])
  }

  func testClampedStepDoesNotPreview() {
    let top = model(volume: 100)
    let topPreviews = capturePreviews(top)
    let topChanges = captureChanges(top)
    top.render.selected = volumeRow
    _ = top.render.onRight()
    XCTAssertTrue(topPreviews().isEmpty)
    XCTAssertTrue(topChanges().isEmpty, "値も書かれない（鳴るのは書けたときだけ）")

    let bottom = model(volume: 5)
    let bottomPreviews = capturePreviews(bottom)
    let bottomChanges = captureChanges(bottom)
    bottom.render.selected = volumeRow
    bottom.render.onLeft()
    XCTAssertTrue(bottomPreviews().isEmpty)
    XCTAssertTrue(bottomChanges().isEmpty)
  }

  func testVolumeStepPreviewsEvenWhenDisabled() {
    let p = model(sound: .preset(.glass), enabled: false)
    let previews = capturePreviews(p)
    let changes = captureChanges(p)
    _ = captureScheduledEnds(p)
    p.render.selected = volumeRow
    _ = p.render.onRight()
    XCTAssertEqual(previews().last?.source, .synth(.glass))
    XCTAssertEqual(changes().map(\.id), [.notificationSoundVolume], "オン/オフは書き換えない")
  }

  func testVolumeStepLightsIndicatorOnTheVolumeRow() {
    let p = model(sound: .preset(.glass))
    let ends = captureScheduledEnds(p)
    p.render.selected = volumeRow
    _ = p.render.onRight()
    XCTAssertEqual(p.render.rowAccessory?.row, volumeRow)
    XCTAssertEqual(ends().count, 1)
    ends()[0]()
    XCTAssertNil(p.render.rowAccessory, "鳴り終わりで畳む")
  }

  func testRootPreviewIgnoresSubpalettePreviewTarget() {
    let p = model(sound: .preset(.glass))
    let previews = capturePreviews(p)
    _ = captureScheduledEnds(p)
    drillIn(p)
    XCTAssertTrue(p.render.onTab())
    p.render.onEscape()
    p.render.selected = volumeRow
    _ = p.render.onRight()
    XCTAssertEqual(previews().last?.event, .done)
  }

  func testFilteringFoldsTheIndicator() {
    let p = model(sound: .preset(.glass))
    _ = captureScheduledEnds(p)
    p.render.selected = volumeRow
    _ = p.render.onRight()
    XCTAssertNotNil(p.render.rowAccessory)
    p.render.query = "テーマ"
    p.render.onQueryChange()
    XCTAssertNil(p.render.rowAccessory)
  }
}
