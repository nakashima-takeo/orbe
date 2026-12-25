import XCTest

@testable import Orbe

final class EmojiFontTests: OrbeTestCase {

  func testRangesContainKnownEmojiPresentationCodepoints() {
    XCTAssertTrue(EmojiPresentationRanges.contains(0x1F600), "😀")
    XCTAssertTrue(EmojiPresentationRanges.contains(0x2705), "✅")
    XCTAssertTrue(EmojiPresentationRanges.contains(0x231A), "⌚")
    XCTAssertTrue(EmojiPresentationRanges.contains(0x1F44D), "👍")
    XCTAssertTrue(EmojiPresentationRanges.contains(0x1F3FB), "肌色修飾子（Emoji_Presentation=Yes）")
  }

  func testRangesExcludeTextPresentationSymbols() {
    XCTAssertFalse(EmojiPresentationRanges.contains(0x203C), "‼")
    XCTAssertFalse(EmojiPresentationRanges.contains(0x2139), "ℹ")
    XCTAssertFalse(EmojiPresentationRanges.contains(0x25AA), "▪")
    XCTAssertFalse(EmojiPresentationRanges.contains(0x25FB), "◻")
    XCTAssertFalse(EmojiPresentationRanges.contains(0x200D), "ZWJ")
    XCTAssertFalse(EmojiPresentationRanges.contains(0xFE0F), "VS16")
  }

  func testConfValueFormat() {
    let value = EmojiPresentationRanges.confValue
    XCTAssertTrue(value.hasPrefix("U+"), "先頭は U+")
    XCTAssertFalse(value.contains(" "), "空白を含まない")
    let pattern = #"^U\+[0-9A-F]{4,5}(-U\+[0-9A-F]{4,5})?$"#
    for part in value.split(separator: ",") {
      XCTAssertNotNil(
        String(part).range(of: pattern, options: .regularExpression), "不正な範囲表記: \(part)")
    }
  }

  func testConfValueFitsGhosttyLineLimit() {
    let line = "font-codepoint-map = \(EmojiPresentationRanges.confValue)=Noto Color Emoji"
    XCTAssertLessThan(line.utf8.count, 4000)
  }
}
