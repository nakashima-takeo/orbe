import Foundation
import XCTest

@testable import Orbe

/// `HarnessTextSanitizer.sanitizeOutputResult` の有界境界、Unicode Tag 除去、および
/// 承認プレビューの `.text` ANSI/OSC・累積走査上限・diff 共通行トリム＆可視化の一貫経路を守る。
extension HarnessTranscriptTests {
  /// `sanitizeOutputResult` の `maxBytes`/`maxLines`・マルチバイト非分割・切り詰め時末尾 `\n` 除去・
  /// 0 以下上限・`maxScanned` 早期打ち切り・Unicode Tag 除去と、承認 diff の可視化一貫性を検証する。
  func testSanitizeOutputResultBoundariesTagStrippingAndDiffVisualization() throws {
    assertSanitizeOutputResultCapsAndNewlineTrim()
    assertSanitizeOutputResultMaxScannedAndTags()
    try assertPermissionDiffPreservesAndVisualizesDangerousScalars()
  }

  /// 承認プレビュー `.text` の CSI/OSC 除去・単独 `\r` → `\n`・複数ブロック横断累積走査上限、
  /// および 32 KiB 超 diff の共通先頭・末尾行前後 2 行残しトリムと 1 行後半変更の切り詰め挙動を守る。
  func testPermissionPreviewTextANSICumulativeScanAndCommonEdgeTrimDiff() throws {
    assertPermissionPreviewTextANSIAndCumulativeScanCap()
    try assertPermissionPreviewDiffTrimsCommonEdgesWithTwoContextLinesAndBidi()
    try assertPermissionPreviewSingleHugeLineTailEditTruncatesToIdenticalWithFlag()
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

  private func assertPermissionPreviewTextANSIAndCumulativeScanCap() {
    // 1. CSI・OSC (BEL / ST 終端) のパラメータとペイロードを除去し、単独 \r および \r\n を \n に正規化する。
    let raw =
      "\u{1B}[31mred\u{1B}[0m\r\u{1B}]0;bel-payload\u{07}mid\r\n\u{1B}]0;st-payload\u{1B}\\end"
    let cleaned = HarnessTextSanitizer.sanitizePermissionContent([.text(raw)])
    XCTAssertFalse(cleaned.truncated)
    XCTAssertEqual(cleaned.items, [.text("red\nmid\nend")])

    // 2. 複数ブロック横断で累積走査上限（maxPermissionScanScalars）に到達したら後続を打ち切る。
    let scanCap = HarnessTextSanitizer.maxPermissionScanScalars
    let chunk = String(repeating: "\u{007F}", count: 100_000)
    let noisyBlocks = Array(repeating: HarnessACPToolContent.text(chunk), count: 6)
    let capped = HarnessTextSanitizer.sanitizePermissionContent(noisyBlocks + [.text("TAIL")])
    XCTAssertTrue(capped.truncated, "複数ブロック横断で累積走査上限を超えたら truncated になる")
    let combined = capped.items.compactMap { item -> String? in
      if case .text(let text) = item { return text }
      return nil
    }.joined()
    XCTAssertFalse(combined.contains("TAIL"), "走査上限到達後の後続 .text は出力されない")

    // 3. ちょうど上限使い切り時は truncated == false、次非空ブロックで打ち切りになる。
    let half = String(repeating: "\u{007F}", count: scanCap / 2)
    let exact = HarnessTextSanitizer.sanitizePermissionContent([.text(half), .text(half)])
    XCTAssertFalse(exact.truncated, "ちょうど上限使い切り時は truncated にしない")
    let overByOne = HarnessTextSanitizer.sanitizePermissionContent([
      .text(half), .text(half), .text("after"),
    ])
    XCTAssertTrue(overByOne.truncated)
    XCTAssertEqual(overByOne.items, [.text(""), .text("")], "使い切り後の次非空 .text は追加せず打ち切る")
  }

  private func assertPermissionPreviewDiffTrimsCommonEdgesWithTwoContextLinesAndBidi() throws {
    let headLines = (0..<500).map {
      String(format: "head-%03d-", $0) + String(repeating: "h", count: 72)
    }
    let tailLines = (0..<500).map {
      String(format: "tail-%03d-", $0) + String(repeating: "t", count: 72)
    }
    let oldText = (headLines + ["old-mid-line"] + tailLines).joined(separator: "\n") + "\n"
    let newText =
      (headLines + ["new-mid-\u{202E}bidi"] + tailLines).joined(separator: "\n") + "\n"
    XCTAssertGreaterThan(oldText.utf8.count, HarnessTextSanitizer.maxPermissionContentBytes)

    let sanitized = HarnessTextSanitizer.sanitizePermissionContent([
      .diff(path: "big.swift", oldText: oldText, newText: newText)
    ])
    XCTAssertTrue(sanitized.truncated, "共通行トリム発生時は truncated == true を返す")
    guard case .diff(_, let safeOld?, let safeNew)? = sanitized.items.first else {
      return XCTFail("トリム済み diff が返っていない")
    }
    XCTAssertFalse(safeOld.contains("head-497-"), "先頭共通行は前後 2 行より前を省く")
    XCTAssertTrue(safeOld.contains("head-498-"), "直前 2 行目の文脈を残す")
    XCTAssertTrue(safeOld.contains("head-499-"), "直前 1 行目の文脈を残す")
    XCTAssertTrue(safeOld.contains("tail-000-"), "直後 1 行目の文脈を残す")
    XCTAssertTrue(safeOld.contains("tail-001-"), "直後 2 行目の文脈を残す")
    XCTAssertFalse(safeOld.contains("tail-002-"), "末尾共通行は前後 2 行より後ろを省く")

    let diff = HarnessDiffBuilder.build(oldText: safeOld, newText: safeNew)
    XCTAssertEqual(diff.removedCount, 1)
    XCTAssertEqual(diff.addedCount, 1)
    XCTAssertTrue(
      diff.rows.contains(.removed(lineNumber: 3, text: "old-mid-line")),
      "32 KiB 超ファイル後半の変更ハンクが削除行として表示される")
    XCTAssertTrue(
      diff.rows.contains(.added(lineNumber: 3, text: "new-mid-\\u{202E}bidi")),
      "後半変更行の Bidi 制御文字も可視化される")
  }

  private func assertPermissionPreviewSingleHugeLineTailEditTruncatesToIdenticalWithFlag() throws {
    let prefix = String(repeating: "a", count: 40 * 1024)
    let sanitized = HarnessTextSanitizer.sanitizePermissionContent([
      .diff(path: "single.txt", oldText: prefix + "-OLD", newText: prefix + "-NEW")
    ])
    XCTAssertTrue(sanitized.truncated)
    guard case .diff(_, let safeOld?, let safeNew)? = sanitized.items.first else {
      return XCTFail("切り詰め済み diff が返っていない")
    }
    XCTAssertEqual(safeOld, safeNew, "1 行 40 KiB の後半変更は折半切り詰め後に前後一致する")
    XCTAssertEqual(HarnessDiffBuilder.build(oldText: safeOld, newText: safeNew), .empty)
  }
}
