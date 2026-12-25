import Foundation
import XCTest

@testable import Orbe

extension HarnessAdapterPresentationTests {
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
      let direct = HarnessTextSanitizer.formatForUntrustedDisplay(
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

    let asciiSpace = HarnessAdapterPresentation.formatCommandForPreview("claude-acp --stdio")
    XCTAssertFalse(asciiSpace.containsHiddenCharacters)
    XCTAssertEqual(asciiSpace.text, "claude-acp --stdio")

    let docRaw = "a\r\n\tb\nc\u{200D}\u{FE0E}\u{FE0F}\u{00A0}\u{3000}d"
    let docPreview = HarnessTextSanitizer.formatForUntrustedDisplay(docRaw)
    XCTAssertFalse(docPreview.containsHiddenCharacters, "既定 multilineDocument モードの挙動を変えない")
    XCTAssertEqual(docPreview.text, "a\n\tb\nc\u{200D}\u{FE0E}\u{FE0F}\u{00A0}\u{3000}d")
  }
}
