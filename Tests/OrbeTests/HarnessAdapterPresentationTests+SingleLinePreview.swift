import Foundation
import XCTest

@testable import Orbe

/// `HarnessSettingsContext.formatForUntrustedDisplay(..., mode: .singleLineCommand)` と
/// `HarnessAdapterPresentation.formatCommandForPreview` の 1 行コマンド向け不可視・制御・非 ASCII 空白
/// 可視化契約、および `.multilineDocument` 既定モードの既存挙動非変更を守る。
extension HarnessAdapterPresentationTests {
  /// `.singleLineCommand` および `formatCommandForPreview` で `\t`・`\n`・`\r\n`（非正規化）・
  /// `U+200D`(ZWJ)・`U+FE0E`(VS15)・`U+FE0F`(VS16)・`U+00A0`(NBSP)・`U+3000` がすべて
  /// `\u{XXXX}` 化＋`containsHiddenCharacters == true` となり、通常 ASCII 空白 `0x20` と
  /// `.multilineDocument` 既定モードの挙動は不変であることを守る。
  func testSingleLineCommandModeEscapesControlsIgnorablesAndNonASCIISpacesWithoutChangingMultiline()
  {
    let cases: [(raw: String, expected: String)] = [
      ("a\tb", "a\\u{0009}b"),
      ("a\nb", "a\\u{000A}b"),
      ("a\r\nb", "a\\u{000D}\\u{000A}b"),
      ("a\u{200D}b", "a\\u{200D}b"),
      ("a\u{FE0E}b", "a\\u{FE0E}b"),
      ("a\u{FE0F}b", "a\\u{FE0F}b"),
      ("a\u{00A0}b", "a\\u{00A0}b"),
      ("a\u{3000}b", "a\\u{3000}b"),
    ]

    for item in cases {
      let direct = HarnessSettingsContext.formatForUntrustedDisplay(
        item.raw, mode: .singleLineCommand)
      XCTAssertTrue(direct.containsHiddenCharacters, "singleLineCommand 検知: \(item.expected)")
      XCTAssertEqual(direct.text, item.expected, "singleLineCommand 出力: \(item.expected)")
      XCTAssertFalse(direct.truncated)

      let preview = HarnessAdapterPresentation.formatCommandForPreview(item.raw)
      XCTAssertTrue(
        preview.containsHiddenCharacters, "formatCommandForPreview 検知: \(item.expected)")
      XCTAssertEqual(preview.text, item.expected, "formatCommandForPreview 出力: \(item.expected)")
      XCTAssertFalse(preview.truncated)
    }

    // 通常の ASCII 空白 (0x20) は不可視文字として誤検知しない。
    let asciiSpace = HarnessAdapterPresentation.formatCommandForPreview("claude-acp --stdio")
    XCTAssertFalse(asciiSpace.containsHiddenCharacters)
    XCTAssertEqual(asciiSpace.text, "claude-acp --stdio")

    // 対の検証: 既定モード (.multilineDocument) は CRLF 正規化と \t/\n/ZWJ/VS15/VS16/非 ASCII 空白の非エスケープを維持する。
    let docRaw = "a\r\n\tb\nc\u{200D}\u{FE0E}\u{FE0F}\u{00A0}\u{3000}d"
    let docPreview = HarnessSettingsContext.formatForUntrustedDisplay(docRaw)
    XCTAssertFalse(docPreview.containsHiddenCharacters, "既定 multilineDocument モードの挙動を変えない")
    XCTAssertEqual(docPreview.text, "a\n\tb\nc\u{200D}\u{FE0E}\u{FE0F}\u{00A0}\u{3000}d")
  }
}
