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

  func testTruncationDoesNotSplitACharacter() {
    let family: Character = "👨‍👩‍👧"
    let output = StepOutput(String(repeating: family, count: Self.limit / 18 + 10))

    XCTAssertTrue(output.isTruncated)
    XCTAssertTrue(output.text.allSatisfy { $0 == family })
    XCTAssertLessThanOrEqual(output.text.utf8.count, Self.limit)
    XCTAssertGreaterThan(output.text.utf8.count, Self.limit - 2 * 18, "残せる分は残す")
  }
}
