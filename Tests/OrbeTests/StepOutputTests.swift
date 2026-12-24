import XCTest

@testable import Orbe

/// ステップの出力が、失敗の原因の出やすい末尾を残して、上限に収まること。
///
/// 壊れると何が起きるか: 失敗の理由が履歴に残らない。後続のステップへ渡した出力が大きすぎて、起動できない。文字が化ける。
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

  /// コマンドの出力は、上限を超えると、末尾の上限分のバイトだけが届くので、文字の途中から始まることがある。
  func testAnOutputThatStartsInsideACharacterBeginsAtTheNextOne() {
    let full = Data((String(repeating: "あ", count: Self.limit / 3) + "z\n").utf8)
    let captured = BackgroundProcess.Captured(data: full.suffix(Self.limit), truncated: true)

    let output = StepOutput(captured)

    XCTAssertTrue(output.isTruncated)
    XCTAssertEqual(output.text, String(repeating: "あ", count: Self.limit / 3 - 1) + "z")
  }

  /// 動いている間は、文字の途中のバイトまでが届いていることがある。
  func testAnOutputOfARunningCommandLeavesOutTheCharacterStillArriving() {
    func text(_ bytes: [UInt8], isRunning: Bool) -> String {
      let captured = BackgroundProcess.Captured(data: Data("ok".utf8) + bytes, truncated: false)
      return StepOutput(captured, isRunning: isRunning).text
    }

    // 続けられる 2 バイト目の範囲が、ほかと違う先頭のバイトも含める。
    for character in ["é", "あ", "\u{800}", "\u{D7FF}", "\u{10000}", "👩", "\u{10FFFF}"] {
      let bytes = Array(character.utf8)
      for count in 1..<bytes.count {
        let arrived = Array(bytes.prefix(count))
        XCTAssertEqual(text(arrived, isRunning: true), "ok", "\(arrived)")
        XCTAssertEqual(text(arrived, isRunning: false), "ok\u{FFFD}", "\(arrived)")
      }
      XCTAssertEqual(text(bytes, isRunning: true), "ok" + character)
    }
    // 何が続いても文字にならないバイトは、動いている間も、不正なバイトがあったことが分かるように残す。
    for bytes: [UInt8] in [
      [0x82], [0xC0], [0xFF], [0xE0, 0x80], [0xED, 0xA0], [0xF4, 0x90, 0x80],
    ] {
      XCTAssertEqual(text(bytes, isRunning: true), text(bytes, isRunning: false), "\(bytes)")
      XCTAssertTrue(text(bytes, isRunning: true).hasPrefix("ok\u{FFFD}"), "\(bytes)")
    }
  }
}
