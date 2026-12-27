import XCTest

@testable import OrbeEditorCore

extension DecorTests {
  func testMailtoTrailingColonCombiningSuffixAndCloserDomain() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let cases: [(String, [String])] = [
      ("mailto:a@example.org,b@example.org: 詳細", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:! ", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:!? 詳細", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:,foo", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:12", ["mailto:a@example.org"]),
      ("mailto:a@example.org,b@example.org:?subject=hello", ["mailto:a@example.org"]),
      ("mailto:a@example.org,a:@example.org", ["mailto:a@example.org"]),
      (
        "mailto:a@example.org,b@example.org#\u{20E3}",
        ["mailto:a@example.org,b@example.org#\u{20E3}"]
      ),
      (
        "mailto:a@example.org,b@example.org?\u{0300}id=123",
        ["mailto:a@example.org,b@example.org?\u{0300}id=123"]
      ),
      ("mailto:a@example.org,b@)", ["mailto:a@example.org"]),
      ("mailto:a@(x,b@)", ["mailto:a@(x"]),
      ("mailto:a@(x,b@example.org:?)", ["mailto:a@(x"]),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(urls(input, schemes: schemes), expected, input)
    }
  }

  func testMailtoFirstRecipientStopsAtNestedSchemeAndScalesLinearly() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let cases: [(String, [String])] = [
      ("mailto:の説明はhttps://example.org/docs", ["https://example.org/docs"]),
      ("mailto:の例:file://remote（検証）/etc/hosts", ["file://remote（検証）/etc/hosts"]),
      ("mailto:mailto:a@example.com", ["mailto:a@example.com"]),
      (
        "mailto:a@example.com:https://example.org/a",
        ["mailto:a@example.com", "https://example.org/a"]
      ),
      (
        "mailto:a@example.com?body=https://example.org/a",
        ["mailto:a@example.com?body=https://example.org/a"]
      ),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(urls(input, schemes: schemes), expected, input)
    }

    let repeated = String(repeating: "mailto:", count: 2_000) + "a@example.com"
    XCTAssertEqual(urls(repeated, schemes: schemes), ["mailto:a@example.com"])
  }

  func testMailtoRewindsOpenBracketsBeforeNestedSchemeAndPreservesMailtoDomains() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let cases: [(String, [String])] = [
      (
        "mailto:help@example.org(https://example.org/help)",
        ["mailto:help@example.org", "https://example.org/help"]
      ),
      (
        "mailto:help@example.org[https://example.org/help]",
        ["mailto:help@example.org", "https://example.org/help"]
      ),
      (
        "mailto:help@example.org((https://example.org/help))",
        ["mailto:help@example.org", "https://example.org/help"]
      ),
      (
        "mailto:a@example.org,b@example.org(https://example.org/help)",
        ["mailto:a@example.org,b@example.org", "https://example.org/help"]
      ),
      (
        "mailto:a@example.org,(https://example.org/help)",
        ["mailto:a@example.org", "https://example.org/help"]
      ),
      ("mailto:(https://example.org/help)", ["https://example.org/help"]),
      (
        "mailto:a@example.org,https://example.org/help",
        ["mailto:a@example.org", "https://example.org/help"]
      ),
      (
        "mailto:a@example.org,x=https://example.org/help",
        ["mailto:a@example.org", "https://example.org/help"]
      ),
      ("mailto:admin@mailto: 詳細", ["mailto:admin@mailto"]),
      ("mailto:a@example.org,admin@mailto: 詳細", ["mailto:a@example.org,admin@mailto"]),
      ("(mailto:admin@mailto:)", ["mailto:admin@mailto"]),
      ("mailto:info@[mailto:relay]", ["mailto:info@[mailto:relay]"]),
      ("mailto:a@example.org,info@[mailto:relay]", ["mailto:a@example.org,info@[mailto:relay]"]),
      ("mailto:info@%5Bmailto:relay%5D", ["mailto:info@%5Bmailto:relay%5D"]),
      (
        "mailto:help@example.org(mailto:other@example.org)",
        ["mailto:help@example.org", "mailto:other@example.org"]
      ),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(urls(input, schemes: schemes), expected, input)
    }
  }

  func testMailtoSeparatesNestedMailtoOutsideDomainPositionAndAllowsPunctuationLocalStart() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let cases: [(String, [String])] = [
      (
        "mailto:help@example.org:mailto:!ops@example.org",
        ["mailto:help@example.org", "mailto:!ops@example.org"]
      ),
      (
        "mailto:help@example.org(mailto:!ops@example.org)",
        ["mailto:help@example.org", "mailto:!ops@example.org"]
      ),
      ("mailto:help@example.org:mailto:?subject=hi", ["mailto:help@example.org"]),
      ("mailto:help@example.org!mailto: 詳細", ["mailto:help@example.org"]),
      ("mailto:admin@mailto:,foo", ["mailto:admin@mailto"]),
      (
        "mailto:admin@mailto:;https://example.org/help",
        ["mailto:admin@mailto", "https://example.org/help"]
      ),
      ("mailto:admin@mailto:!ops@example.org", ["mailto:!ops@example.org"]),
      ("mailto:a@example.org,admin@mailto:! 詳細", ["mailto:a@example.org,admin@mailto"]),
      ("mailto:admin@mailto:.", ["mailto:admin@mailto"]),
      ("mailto:admin@社内mailto: 詳細", ["mailto:admin@社内mailto"]),
      ("mailto:admin@社内mailto:! 詳細", ["mailto:admin@社内mailto"]),
      ("mailto:info@例え.テストmailto:?subject=hi", ["mailto:info@例え.テスト"]),
      ("mailto:info@例え.テストmailto:#frag", ["mailto:info@例え.テスト"]),
      ("mailto:info@例え.テストmailto:?,foo", ["mailto:info@例え.テスト"]),
      (
        "mailto:a@example.org,admin@社内mailto:!? 詳細",
        ["mailto:a@example.org,admin@社内mailto"]
      ),
      (
        "(mailto:a@example.org,admin@社内mailto:?)",
        ["mailto:a@example.org,admin@社内mailto"]
      ),
      ("mailto:a@example.org,admin@mailto:?subject=hi", ["mailto:a@example.org"]),
      ("mailto:の説明はmailto:a@example.com", ["mailto:a@example.com"]),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(urls(input, schemes: schemes), expected, input)
    }
  }

  func testMailtoInvalidSubsequentRecipientSuffixScalesLinearly() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let repeated = String(repeating: "mailto:a@b.com,b@c:?", count: 2_000)
    let expected = Array(repeating: "mailto:a@b.com", count: 1_999) + ["mailto:a@b.com,b@c"]
    var detected: [String] = []
    let elapsed = ContinuousClock().measure {
      detected = urls(repeated, schemes: schemes)
    }
    XCTAssertEqual(detected, expected)
    XCTAssertLessThan(elapsed, .seconds(1))
  }
}
