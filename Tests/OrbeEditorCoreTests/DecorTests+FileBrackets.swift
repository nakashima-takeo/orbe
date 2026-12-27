import XCTest

@testable import OrbeEditorCore

extension DecorTests {
  func testFileURLBalancesFullwidthBracketsBeforeSuffixWhileWebAndMailtoStop() {
    let balancedCases: [(String, [String])] = [
      ("file:///tmp/（…）/etc/hosts", ["file:///tmp/（…）/etc/hosts"]),
      ("file://remote（検証）/etc/hosts", ["file://remote（検証）/etc/hosts"]),
      ("file://（ホスト名）/etc/hosts", ["file://（ホスト名）/etc/hosts"]),
      (
        "file://remote（検証）/docs/a.html?next=https://example.org",
        ["file://remote（検証）/docs/a.html?next=https://example.org"]
      ),
      ("file:///tmp/「省略」/etc/hosts", ["file:///tmp/「省略」/etc/hosts"]),
      ("file:///tmp/dir（1）/etc/hosts", ["file:///tmp/dir（1）/etc/hosts"]),
      ("file:///Users/me/資料（確定）.pdf", ["file:///Users/me/資料（確定）.pdf"]),
      ("file:///etc/hosts（1）%2Ebak", ["file:///etc/hosts（1）%2Ebak"]),
      ("file:///etc/hosts（旧）#L12", ["file:///etc/hosts（旧）#L12"]),
      ("file:///tmp/a.swift#L12（定義）", ["file:///tmp/a.swift#L12"]),
      ("file:///tmp/a（1）.swift#L12（定義）", ["file:///tmp/a（1）.swift#L12"]),
      ("file:///tmp/a.swift?x=1（注）", ["file:///tmp/a.swift?x=1"]),
      ("参照（file:///tmp/a（1）.swift#L12）。", ["file:///tmp/a（1）.swift#L12"]),
      ("file:///tmp/dir（1）-tmp（2）/etc/hosts", ["file:///tmp/dir（1）-tmp（2）/etc/hosts"]),
      ("file:///tmp/（…", ["file:///tmp/（…"]),
      ("参照（file:///tmp/（…）/etc/hosts）。", ["file:///tmp/（…）/etc/hosts"]),
      ("(file:///tmp/（1）/a.swift)", ["file:///tmp/（1）/a.swift"]),
      ("（file:///tmp/(1)/a.swift）", ["file:///tmp/(1)/a.swift"]),
      ("file:///tmp/（…）、file:///var/a.swift", ["file:///tmp/（…）", "file:///var/a.swift"]),
      ("参照（file:///tmp/a.swift）。", ["file:///tmp/a.swift"]),
      ("「file:///tmp/a.swift」", ["file:///tmp/a.swift"]),
      ("＂file:///tmp/a.swift＂", ["file:///tmp/a.swift"]),
      ("“file:///tmp/a.swift”", ["file:///tmp/a.swift"]),
      ("＜file:///tmp/a.swift＞", ["file:///tmp/a.swift"]),
      ("file:///tmp/a.swift、file:///tmp/b.swift", ["file:///tmp/a.swift", "file:///tmp/b.swift"]),
    ]
    for (input, expected) in balancedCases {
      XCTAssertEqual(urls(input), expected, input)
    }

    let pairs: [(String, String)] = [
      ("（", "）"), ("「", "」"), ("『", "』"), ("【", "】"), ("〔", "〕"), ("〈", "〉"),
      ("《", "》"), ("［", "］"), ("｛", "｝"), ("｟", "｠"), ("｢", "｣"),
    ]
    let allSchemes: LinkDetector.Schemes = [.web, .file, .mailto]
    for (open, close) in pairs {
      XCTAssertEqual(
        urls("file:///tmp/a\(open)1\(close)/b.txt"), ["file:///tmp/a\(open)1\(close)/b.txt"])
      XCTAssertEqual(urls("\(open)file:///tmp/a.txt\(close)"), ["file:///tmp/a.txt"])
      XCTAssertEqual(
        urls("https://example.org/b\(open)補足\(close)", schemes: allSchemes),
        ["https://example.org/b"])
      XCTAssertEqual(
        urls("mailto:a@example.com\(open)担当\(close)", schemes: allSchemes),
        ["mailto:a@example.com"])
    }
  }

  func testFileURLIncludesNonASCIIPunctuationInsideOpenBracketsBeforeSuffix() {
    let allSchemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let cases: [(String, [String])] = [
      ("file:///tmp/（A、B）/etc/hosts", ["file:///tmp/（A、B）/etc/hosts"]),
      ("file://localhost/tmp/（A、B）/etc/hosts", ["file://localhost/tmp/（A、B）/etc/hosts"]),
      ("file://remote（東京、大阪）/etc/hosts", ["file://remote（東京、大阪）/etc/hosts"]),
      (
        "file://remote（東京、大阪）/a?next=https://example.org",
        ["file://remote（東京、大阪）/a?next=https://example.org"]
      ),
      ("file://（未閉鎖。次の文はhttps://example.org", ["https://example.org"]),
      ("file:///tmp/(A、B)/etc/hosts", ["file:///tmp/(A、B)/etc/hosts"]),
      ("file:///tmp/（旧：1）/etc/hosts", ["file:///tmp/（旧：1）/etc/hosts"]),
      ("file://test\u{0D4E}/（A、B）.txt", ["file://test\u{0D4E}/（A、B）.txt"]),
      ("file://test\u{0D4E}/（A、B）/etc/hosts", ["file://test\u{0D4E}/（A、B）/etc/hosts"]),
      ("file://（例：file:///tmp/a.txt）", ["file:///tmp/a.txt"]),
      ("file://（例、file:///tmp/a.txt）", ["file:///tmp/a.txt"]),
      ("file://（例：/tmp/a）と「https://example.org」", ["https://example.org"]),
      ("file://（質問？/tmp/a）と「https://example.org」", ["https://example.org"]),
      (
        "file:///tmp/(x#\u{20E3}、https://example.org",
        ["file:///tmp/(x#\u{20E3}", "https://example.org"]
      ),
      (
        "file:///tmp/（A、B）.txt、file:///var/log/a.log",
        ["file:///tmp/（A、B）.txt", "file:///var/log/a.log"]
      ),
      (
        "参照（file:///tmp/a.swift、file:///tmp/b.swift）。",
        ["file:///tmp/a.swift", "file:///tmp/b.swift"]
      ),
      ("file:///tmp/（A、B）。", ["file:///tmp/（A、B）"]),
      ("file:///tmp/（A、B）#L12（定義）", ["file:///tmp/（A、B）#L12"]),
      ("file:///tmp/（未閉鎖#L12。次", ["file:///tmp/（未閉鎖#L12"]),
      ("file:///tmp/（A＂B）/etc/hosts", ["file:///tmp/（A"]),
      ("https://example.org/(A、B)/c", ["https://example.org/(A"]),
      ("mailto:a@example.org?(A、B)", ["mailto:a@example.org?(A"]),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(urls(input, schemes: allSchemes), expected, input)
    }
  }

  func testFullwidthBracketsIgnoreCombiningMarksAndScaleLinearly() {
    XCTAssertEqual(
      urls("file:///tmp/a\u{FF08}\u{0301}b）"), ["file:///tmp/a\u{FF08}\u{0301}b"],
      "結合文字付き全角開き括弧は開き括弧に計上しない")
    XCTAssertEqual(
      urls("file:///tmp/a\u{FF09}\u{0301}b"), ["file:///tmp/a\u{FF09}\u{0301}b"],
      "結合文字付き全角閉じ括弧は終端として誤判定しない")
    XCTAssertEqual(
      urls("https://example.org/a\u{FF08}\u{0301}b"), ["https://example.org/a\u{FF08}\u{0301}b"])

    let manyOpens = "file:///tmp/" + String(repeating: "（", count: 10_000) + "a.swift"
    XCTAssertEqual(urls(manyOpens), [manyOpens])
    let repeatedOpens = String(repeating: "file:///tmp/（", count: 2_000) + "a.swift"
    XCTAssertEqual(urls(repeatedOpens), [repeatedOpens])
  }

  func testFileURLAuthorityStopsAtNestedSchemeAndScalesLinearly() {
    let allSchemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let cases: [(String, [String])] = [
      ("file://の利用例「file:///tmp/a.txt」", ["file:///tmp/a.txt"]),
      ("file://（例:file:///tmp/a.txt）", ["file:///tmp/a.txt"]),
      ("file://（例:file://localhost/tmp/a.txt）", ["file://localhost/tmp/a.txt"]),
      ("file://（例:file://server、https://example.org）", ["https://example.org"]),
      ("file://の例「file://localhost」と「https://example.org」", ["https://example.org"]),
      ("file://の利用例「file://server」「file:///tmp/a.txt」", ["file:///tmp/a.txt"]),
      ("file://の利用例「file://remote（検証）/etc/hosts」", ["file://remote（検証）/etc/hosts"]),
      ("file://（例:file://利用例「file:///tmp/a.txt」）", ["file:///tmp/a.txt"]),
      ("file://の説明https://example.org", ["https://example.org"]),
      ("file://file:///tmp/a.txt", ["file:///tmp/a.txt"]),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(urls(input, schemes: allSchemes), expected, input)
    }

    let repeatedSchemes = String(repeating: "file://", count: 2_000) + "/tmp/a.txt"
    XCTAssertEqual(urls(repeatedSchemes, schemes: allSchemes), ["file:///tmp/a.txt"])

    let repeatedOpenSchemes = String(repeating: "file://（", count: 2_000) + "/tmp/a.txt"
    XCTAssertEqual(urls(repeatedOpenSchemes, schemes: allSchemes), ["file://（/tmp/a.txt"])
  }

  func testRegionalIndicatorAuthorityScalesLinearly() {
    let allSchemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let input = "file://" + String(repeating: "🇯🇵", count: 8_000) + "「file:///tmp/test.txt」"
    XCTAssertEqual(urls(input, schemes: allSchemes), ["file:///tmp/test.txt"])
  }
}
