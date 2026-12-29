import XCTest

@testable import Orbe

final class StepOutputTests: OrbeTestCase {
  private static let limit = 256 * 1024

  func testOutputOverTheLimitKeepsItsTailAndIsMarked() {
    let full = String(repeating: "x", count: Self.limit)

    let within = StepOutput(full)
    XCTAssertEqual(within.text, full)
    XCTAssertFalse(within.isTruncated)

    let over = StepOutput("ab" + full)
    XCTAssertEqual(over.text, full)
    XCTAssertTrue(over.isTruncated)
  }

  func testAnOutputThatStartsInsideACharacterBeginsAtTheNextOne() {
    let full = Data((String(repeating: "あ", count: Self.limit / 3) + "z\n").utf8)
    let captured = BackgroundProcess.Captured(data: full.suffix(Self.limit), truncated: true)

    let output = StepOutput(captured)

    XCTAssertTrue(output.isTruncated)
    XCTAssertEqual(output.text, String(repeating: "あ", count: Self.limit / 3 - 1) + "z")
  }

  func testAnOutputOfARunningCommandLeavesOutTheCharacterStillArriving() {
    func text(_ bytes: [UInt8], isRunning: Bool) -> String {
      let captured = BackgroundProcess.Captured(data: Data("ok".utf8) + bytes, truncated: false)
      return StepOutput(captured, isRunning: isRunning).text
    }

    for character in ["é", "あ", "\u{800}", "\u{D7FF}", "\u{10000}", "👩", "\u{10FFFF}"] {
      let bytes = Array(character.utf8)
      for count in 1..<bytes.count {
        let arrived = Array(bytes.prefix(count))
        XCTAssertEqual(text(arrived, isRunning: true), "ok", "\(arrived)")
        XCTAssertEqual(text(arrived, isRunning: false), "ok\u{FFFD}", "\(arrived)")
      }
      XCTAssertEqual(text(bytes, isRunning: true), "ok" + character)
    }
    for bytes: [UInt8] in [
      [0x82], [0xC0], [0xFF], [0xE0, 0x80], [0xED, 0xA0], [0xF4, 0x90, 0x80],
    ] {
      XCTAssertEqual(text(bytes, isRunning: true), text(bytes, isRunning: false), "\(bytes)")
      XCTAssertTrue(text(bytes, isRunning: true).hasPrefix("ok\u{FFFD}"), "\(bytes)")
    }
  }
}
