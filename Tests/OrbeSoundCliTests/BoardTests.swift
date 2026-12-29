import OrbeTestSupport
import XCTest

@testable import OrbeSound
@testable import orbe_sound

final class BoardTests: XCTestCase {

  func testBoardWritesEveryEntryAndTheIndex() throws {
    let dir = TestScratch.caseDir
      .appendingPathComponent("orbe-sound-board-test-\(UUID().uuidString)", isDirectory: true)

    let index = try generateBoard(to: dir, rate: 8000, volume: 70)
    XCTAssertEqual(index.lastPathComponent, "index.html")

    let html = try String(contentsOf: index, encoding: .utf8)
    for family in NotificationSound.allCases {
      for event in AgentSoundEvent.allCases {
        let file = "\(family.rawValue)-\(event.rawValue).wav"
        XCTAssertTrue(
          FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path),
          "\(file) が書かれていない")
        XCTAssertTrue(html.contains(file), "index.html が \(file) を参照していない")
      }
    }
    for entry in Scratch.entries {
      XCTAssertTrue(
        FileManager.default.fileExists(
          atPath: dir.appendingPathComponent("\(entry.name).wav").path),
        "\(entry.name).wav が書かれていない")
      XCTAssertTrue(html.contains(entry.name), "index.html に \(entry.name) が載っていない")
    }
  }

  func testCatalogRowsPairEachFamilysEventsInOrder() throws {
    let dir = TestScratch.caseDir
      .appendingPathComponent("orbe-sound-board-test-\(UUID().uuidString)", isDirectory: true)
    let html = try String(
      contentsOf: generateBoard(to: dir, rate: 8000, volume: 70), encoding: .utf8)

    var expected: [String] = []
    for family in NotificationSound.allCases {
      expected.append(family.rawValue)
      expected += AgentSoundEvent.allCases.map { "\(family.rawValue)/\($0.rawValue)" }
    }
    expected += Scratch.entries.map(\.name)

    XCTAssertEqual(
      try captures("class=\"fname\">([^<]*)<|data-name=\"([^\"]*)\"", in: html), expected,
      "行見出しとカードの並びが 案 → イベント順 になっていない")
    XCTAssertEqual(
      try captures("class=\"colhead\">([^<]*)<", in: html),
      AgentSoundEvent.allCases.map(\.rawValue), "列見出しがカードの並び順と食い違う")
  }

  func testWavePointsNormalizeHeightAndCollapseSilence() {
    XCTAssertEqual(
      wavePoints([Float](repeating: 0.01, count: 100), buckets: 4),
      "0,1.0 1,1.0 2,1.0 3,1.0 3,31.0 2,31.0 1,31.0 0,31.0")
    XCTAssertEqual(
      wavePoints([Float](repeating: 0, count: 100), buckets: 2), "0,16.0 1,16.0 1,16.0 0,16.0")
  }

  private func captures(_ pattern: String, in text: String) throws -> [String] {
    let regex = try NSRegularExpression(pattern: pattern)
    let range = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: range).compactMap { match in
      (1..<match.numberOfRanges)
        .compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        .first
    }
  }
}
