import XCTest

@testable import Orbe

/// 統一識別子規約（単一セグメント 1〜64 B・修飾名 `<plugin>:<name>`・単発スキル限定の予約語 `model`・禁止文字）を守る。
final class HarnessIdentifierTests: OrbeTestCase {
  func testSegmentAcceptsLowercaseAlnumWithHyphenUnderscoreUpTo64Bytes() {
    let maxSegment = String(repeating: "a", count: HarnessIdentifier.maxSegmentBytes)
    for valid in ["a", "0x", "review-1_a", maxSegment] {
      XCTAssertTrue(HarnessIdentifier.isValidSegment(valid), valid)
    }
    for invalid in ["", maxSegment + "a", "-a", "_a", "Review", "a.b", "a b", "a:b", "ä"] {
      XCTAssertFalse(HarnessIdentifier.isValidSegment(invalid), invalid)
    }
  }

  func testQualifiedNameRequiresExactlyOneColonBetweenValidSegments() {
    let maxSegment = String(repeating: "a", count: HarnessIdentifier.maxSegmentBytes)
    XCTAssertEqual(
      HarnessIdentifier.parseRoleName("p:reviewer"),
      HarnessIdentifier.QualifiedName(plugin: "p", localName: "reviewer"))
    XCTAssertEqual(
      HarnessIdentifier.parseRoleName("\(maxSegment):\(maxSegment)")?.rawValue.utf8.count,
      HarnessIdentifier.maxQualifiedNameBytes)
    for invalid in [":a", "a:", "a::b", "a:b:c", "P:a", "a:\(maxSegment)a"] {
      XCTAssertNil(HarnessIdentifier.parseRoleName(invalid), invalid)
      XCTAssertNil(HarnessIdentifier.parseSkillName(invalid), invalid)
    }
  }

  func testModelIsReservedOnlyForStandaloneSkills() {
    XCTAssertNil(HarnessIdentifier.parseSkillName("model"))
    XCTAssertFalse(HarnessIdentifier.isValidStandaloneSkillName("model"))
    XCTAssertEqual(
      HarnessIdentifier.parseSkillName("p:model"),
      HarnessIdentifier.QualifiedName(plugin: "p", localName: "model"))
    XCTAssertTrue(HarnessIdentifier.isValidRoleName("model"))
    XCTAssertTrue(HarnessIdentifier.isValidPluginName("model"))
  }

  func testForbiddenCharactersAllowOnlyTabAndNewlineAmongControls() {
    XCTAssertFalse(HarnessIdentifier.containsForbiddenScalarCharacter("日本語\tタブ\n改行"))
    for forbidden in [
      "\u{0}", "\u{7F}", "\r", "\u{1B}", "\u{202E}", "\u{2066}", "\u{2028}", "\u{2029}",
    ] {
      XCTAssertTrue(
        HarnessIdentifier.containsForbiddenScalarCharacter("a\(forbidden)b"),
        forbidden.unicodeScalars.map { String($0.value, radix: 16) }.joined())
    }
  }
}
