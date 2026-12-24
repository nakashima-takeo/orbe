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
}
