import XCTest

@testable import OrbeSound
@testable import orbe_sound

final class ScratchTests: XCTestCase {

  func testEntryNamesDoNotShadowCatalogNames() {
    let catalog = Set(NotificationSound.allCases.map(\.rawValue))
    for entry in Scratch.entries {
      XCTAssertFalse(catalog.contains(entry.name), "\(entry.name) はカタログ名に隠れて届かない")
    }
  }

  func testEntryNamesAreUniqueAndSafeForFileURLAndHTML() {
    let names = Scratch.entries.map(\.name)
    XCTAssertEqual(Set(names).count, names.count, "名前が重複している: \(names)")
    for name in names {
      XCTAssertNotNil(
        name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression),
        "board / WAV / URL を壊し得る名前: \(name)")
    }
  }

  func testEntriesRenderFiniteAndUnclipped() {
    for entry in Scratch.entries {
      let samples = SoundRenderer.render(
        program: entry.program, volume: 100, sampleRate: 8000, seedKey: entry.name)
      var peak: Float = 0
      var finite = true
      for sample in samples {
        if !sample.isFinite { finite = false }
        peak = max(peak, abs(sample))
      }
      XCTAssertTrue(finite, "\(entry.name) に NaN / Inf")
      XCTAssertGreaterThan(peak, 0.001, "\(entry.name) が無音")
      XCTAssertLessThanOrEqual(peak, 1, "\(entry.name) がクリップ")
    }
  }
}
