import Foundation
import XCTest

@testable import Orbe

/// `HarnessTextSanitizer.sanitizeOutputResult` の有界境界、Unicode Tag 除去、および
/// 承認プレビュー diff の原本保持→`HarnessDiffBuilder` 可視化の一貫経路を守る。
extension HarnessTranscriptTests {
  /// `sanitizeOutputResult` の `maxBytes`/`maxLines`・マルチバイト非分割・切り詰め時末尾 `\n` 除去・
  /// 0 以下上限・`maxScanned` 早期打ち切り・Unicode Tag 除去と、承認 diff の可視化一貫性を検証する。
  func testSanitizeOutputResultBoundariesTagStrippingAndDiffVisualization() throws {
    assertSanitizeOutputResultCapsAndNewlineTrim()
    assertSanitizeOutputResultMaxScannedAndTags()
    try assertPermissionDiffPreservesAndVisualizesDangerousScalars()
  }

  private func assertSanitizeOutputResultCapsAndNewlineTrim() {
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("", maxBytes: 10, maxLines: 5),
      .init(text: "", bytes: 0, lines: 0, truncated: false, scanned: 0))
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("abc", maxBytes: 0, maxLines: 5),
      .init(text: "", bytes: 0, lines: 0, truncated: true, scanned: 0))
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("abc", maxBytes: -1, maxLines: 5),
      .init(text: "", bytes: 0, lines: 0, truncated: true, scanned: 0))
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("abc", maxBytes: 10, maxLines: 0),
      .init(text: "", bytes: 0, lines: 0, truncated: true, scanned: 0))

    // マルチバイト文字（3B）は上限 5B で分割せず 1 文字（3B）で切り詰める。
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("あい", maxBytes: 5, maxLines: 5),
      .init(text: "あ", bytes: 3, lines: 1, truncated: true, scanned: 2),
      "マルチバイト文字の途中で UTF-8 を分割しない")
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("あい", maxBytes: 6, maxLines: 5),
      .init(text: "あい", bytes: 6, lines: 1, truncated: false, scanned: 2))

    // maxLines 境界と finish(truncated: true) の末尾 \n 除去。
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("a\nb\n", maxBytes: 64, maxLines: 2),
      .init(text: "a\nb\n", bytes: 4, lines: 2, truncated: false, scanned: 4),
      "未切り詰め時は末尾改行を保持する")
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("a\nb\nc", maxBytes: 64, maxLines: 2),
      .init(text: "a\nb", bytes: 3, lines: 2, truncated: true, scanned: 5),
      "行数超過の切り詰め時は末尾 \\n を除去してバイト数も減算する")
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult("a\nb", maxBytes: 2, maxLines: 5),
      .init(text: "a", bytes: 1, lines: 1, truncated: true, scanned: 3),
      "バイト超過で末尾 \\n が残る場合も finish(truncated: true) で除去する")
  }

  private func assertSanitizeOutputResultMaxScannedAndTags() {
    // maxScanned (= maxBytes * 8 = 32) 到達で制御文字連打を早期打ち切りする。
    let noisy = String(repeating: "\u{0007}", count: 40) + "tail"
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult(noisy, maxBytes: 4, maxLines: 5),
      .init(text: "", bytes: 0, lines: 0, truncated: true, scanned: 32),
      "maxScanned 到達で後続テキストまで走査せず早期打ち切りする")

    // Unicode Tag 全域の端点（U+E0000 / U+E0041 / U+E007F）を除去する。
    let tagged = "ok\u{E0000}\u{E0041}\u{E007F}!"
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeOutputResult(tagged, maxBytes: 64, maxLines: 5),
      .init(text: "ok!", bytes: 3, lines: 1, truncated: false, scanned: 6))
    XCTAssertEqual(HarnessTextSanitizer.sanitizeTitle(tagged), "ok!")
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeTitle("\u{1B}[31mA\u{1B}[0m\u{1B}]0;osc\u{07}B"),
      "AB",
      "ANSI CSI と OSC ペイロードを完全に除去する")
  }

  private func assertPermissionDiffPreservesAndVisualizesDangerousScalars() throws {
    let trojan = "ok\u{202E}\u{E0041}\u{0007}\r\u{2028}\n"
    let sanitized = HarnessTextSanitizer.sanitizePermissionContent([
      .diff(path: "trojan.swift", oldText: "ok\n", newText: trojan)
    ])
    guard case .diff(_, let oldText, let newText)? = sanitized.items.first else {
      return XCTFail("承認プレビューから diff が返っていない")
    }
    let diff = HarnessDiffBuilder.build(oldText: oldText, newText: newText)
    XCTAssertEqual(diff.removedCount, 1)
    XCTAssertEqual(diff.addedCount, 1)
    XCTAssertEqual(
      diff.rows,
      [
        .removed(lineNumber: 1, text: "ok"),
        .added(lineNumber: 1, text: "ok\\u{202E}\\u{E0041}\\u{0007}\\u{000D}\\u{2028}"),
      ],
      "承認プレビューは diff 原本を保持し、HarnessDiffBuilder が危険スカラを可視化する")
  }
}
