import Foundation
import XCTest

@testable import OrbeEditorCore

@MainActor
final class DecorTests: XCTestCase {

  func testIndentUnitIsTheMostFrequentNeighbourDifference() {
    XCTAssertEqual(Indentation.detect(in: "a\n  b\n    c\n  d\ne\n".utf16).unit, 2)
    XCTAssertEqual(Indentation.detect(in: "a\n    b\n        c\n    d\n".utf16).unit, 4)
    XCTAssertEqual(Indentation.detect(in: "a\n        b\na\n        b\n".utf16).unit, 8)
    XCTAssertEqual(Indentation.detect(in: "flat\nflat\n".utf16).unit, 4, "候補が無ければ 4")
    XCTAssertEqual(Indentation.detect(in: "".utf16).unit, 4)
    XCTAssertEqual(Indentation.detect(in: "a\n   b\n      c\n".utf16).unit, 4, "3 の段は候補に無い")
  }

  func testIndentUnitTiesPreferTheSmallerAndSkipBlankAndTabLines() {
    XCTAssertEqual(Indentation.detect(in: "a\n  b\n      c\n".utf16).unit, 2, "2 と 4 が 1 回ずつなら 2")
    XCTAssertEqual(
      Indentation.detect(in: "      a\n\n    b\n".utf16).unit, 2, "空行を飛ばして 6 と 4 が対（飛ばさなければ 4）")
    XCTAssertEqual(Indentation.detect(in: "  a\n    \n  b\n".utf16).unit, 4, "空白だけの行は隣でない（数えれば 2）")
    XCTAssertEqual(
      Indentation.detect(in: "  a\r\n    \r\n  b\r\n".utf16).unit, 4, "CRLF の空白だけの行も隣でない（数えれば 2）")
    XCTAssertEqual(Indentation.detect(in: "a\n\tb\n  c\n".utf16).unit, 4, "タブの行は前後の対を切る（切らなければ 2）")
  }

  func testIndentationUsesTabsWhenTabIndentedLinesOutnumberSpaceIndentedOnes() {
    XCTAssertTrue(Indentation.detect(in: "a\n\tb\n\t\tc\n    d\n".utf16).usesTabs)
    XCTAssertFalse(Indentation.detect(in: "a\n\tb\n    c\n".utf16).usesTabs, "同数なら空白")
    XCTAssertTrue(Indentation.detect(in: "a\n\tb\n c\n\t\n".utf16).usesTabs, "1 個のスペースと空白だけの行は数えない")
    XCTAssertTrue(Indentation.detect(in: "a\n  \tb\n".utf16).usesTabs, "空白の途中のタブも数える")
    XCTAssertFalse(Indentation.detect(in: "".utf16).usesTabs)
  }

  func testLineBreakIsTheMajorityAndNormalizesEveryBreak() {
    func detect(_ text: String) -> LineBreak { LineBreak.detect(in: text.utf16) }
    XCTAssertEqual(detect("a\r\nb\r\nc\n"), .crlf)
    XCTAssertEqual(detect("a\r\nb\nc\n"), .lf)
    XCTAssertEqual(detect("a\r\nb\n"), .lf, "同数は LF")
    XCTAssertEqual(detect("abc"), .lf, "改行の無い本文は LF")
    XCTAssertEqual(LineBreak.crlf.normalize("a\nb\r\nc\rd"), "a\r\nb\r\nc\r\nd")
    XCTAssertEqual(LineBreak.lf.normalize("a\r\nb\rc\n"), "a\nb\nc\n")
    XCTAssertEqual(LineBreak.lf.normalize("🇯🇵\r\n"), "🇯🇵\n", "書記素を割らない")
  }

  func testBoundaryWhitespaceOnly() {
    XCTAssertEqual(WhitespaceRuns.runs(in: "a b".utf16), [], "単語間の 1 個には出ない")
    XCTAssertEqual(WhitespaceRuns.runs(in: "  a  b c ".utf16), [0..<2, 3..<5, 8..<9])
    XCTAssertEqual(WhitespaceRuns.runs(in: " a".utf16), [0..<1], "行頭は 1 個でも出る")
    XCTAssertEqual(WhitespaceRuns.runs(in: "a \r".utf16), [1..<2], "CR は行の外（行末の 1 個が出る）")
    XCTAssertEqual(WhitespaceRuns.runs(in: "\ta\tb".utf16), [], "タブには出ない")
    XCTAssertEqual(WhitespaceRuns.runs(in: "a\u{00A0}b".utf16), [], "NBSP には出ない")
    XCTAssertEqual(WhitespaceRuns.runs(in: "   ".utf16), [0..<3])
    XCTAssertEqual(WhitespaceRuns.runs(in: "".utf16), [])
    XCTAssertEqual(WhitespaceRuns.runs(in: "a \rb".utf16), [], "途中の CR の前の 1 個は単語間")
    XCTAssertEqual(WhitespaceRuns.runs(in: " \r".utf16), [0..<1])
    XCTAssertEqual(WhitespaceRuns.runs(in: "a  b \r".utf16), [1..<3, 4..<5])
  }

  func urls(_ line: String, schemes: LinkDetector.Schemes = .all) -> [String] {
    LinkDetector.links(in: line, schemes: schemes).map(\.raw)
  }

  func testLinksStartWithAllowedSchemesAndStopAtStructuralCharacters() {
    XCTAssertEqual(
      urls("see https://example.com/a?b=1#c and http://x.y and file:///tmp/a.txt#L10-L20"),
      [
        "https://example.com/a?b=1#c", "http://x.y", "file:///tmp/a.txt#L10-L20",
      ])
    XCTAssertEqual(
      urls("<https://a.b/c> \"https://d.e\" `file:///f/g.swift`"),
      [
        "https://a.b/c", "https://d.e", "file:///f/g.swift",
      ])
    XCTAssertEqual(urls("ftp://a.b example.com www.x.y"), [], "対象外スキーム・bare domain は取らない")
    XCTAssertEqual(urls("https:// file://"), [], "本体が無ければ取らない")
    XCTAssertEqual(
      urls("see file:///tmp/a.txt and https://example.com", schemes: .web),
      ["https://example.com"], ".web 指定時は file:// を検出しない")
    XCTAssertEqual(
      urls("see file:///tmp/a.txt and https://example.com", schemes: .file),
      ["file:///tmp/a.txt"], ".file 指定時は http(s):// を検出しない")
  }

  func testFileURLBoundariesAndRawPreservation() {
    XCTAssertEqual(
      urls("\"file://\\(file.path)\" \"https://\\(host)/api\" https://[invalid https://。"),
      [], "Swift 文字列補間や壊れた構文は検出しない")
    XCTAssertEqual(
      urls(
        "file://のリンク 「file://」 file://. file://localhost file://localhost?a/b file://localhost#a/b"
      ),
      [], "パス開始の / が無い file:// 記述（?・# 以降にのみ / がある場合を含む）は検出しない")
    XCTAssertEqual(
      urls("profile:///tmp/a x-file:///tmp/a foo.https://a.b a+https://a.b"),
      [], "RFC 3986 スキーム文字の直後はスキーム途中として除外する")
    XCTAssertEqual(
      urls(
        "(file:///a) [file:///b] 'file:///c' url:file:///d href=file:///e prefix_file:///f 参照file:///g"
      ),
      [
        "file:///a", "file:///b", "file:///c", "file:///d", "file:///e", "file:///f", "file:///g",
      ], "非スキーム文字や日本語の直後は検出する")
    XCTAssertEqual(
      urls("file:/// file://localhost/ file:///tmp/設計.md#L10 file:///tmp/a%20b.txt"),
      ["file:///", "file://localhost/", "file:///tmp/設計.md#L10", "file:///tmp/a%20b.txt"])
    XCTAssertEqual(
      urls("file:///tmp/\u{202E}a.txt https://example.com/\u{200B}a"),
      ["file:///tmp/\u{202E}a.txt", "https://example.com/\u{200B}a"],
      "不可視・Bidi 制御文字はパーセント符号化せず元記述文字列のまま返す")
  }

  func testTheQuickCheckNeverMissesALink() {
    for line in [
      "see https://example.com/a and http://x.y", "file:///tmp/a.txt", "https:/a.b", "a :// b",
      "http:/ /x", "x:/", "", "日本語 https://a.b/c 😀", "日本語 file:///tmp/a.txt",
    ] where !urls(line).isEmpty {
      XCTAssertTrue(LinkDetector.mayContainLinks(line.utf16), line)
    }
  }

  func testTrailingPunctuationAndUnbalancedClosersAreTrimmed() {
    XCTAssertEqual(urls("https://a.b/c."), ["https://a.b/c"])
    XCTAssertEqual(
      LinkDetector.links(in: "(https://a.b/c).", schemes: .all).map(\.range),
      [NSRange(location: 1, length: 13)])
    XCTAssertEqual(urls("(https://a.b/c)."), ["https://a.b/c"])
    XCTAssertEqual(urls("(file:///tmp/a.txt)."), ["file:///tmp/a.txt"])
    XCTAssertEqual(
      urls("https://en.wikipedia.org/wiki/Foo_(bar)"), ["https://en.wikipedia.org/wiki/Foo_(bar)"])
    XCTAssertEqual(urls("[https://a.b/c]"), ["https://a.b/c"])
    XCTAssertEqual(urls("https://a.b/c?x=1;"), ["https://a.b/c?x=1"])
    XCTAssertEqual(urls("'https://a.b/c'"), ["https://a.b/c"])
    XCTAssertEqual(urls("https://a.b/c!?:,"), ["https://a.b/c"])
    XCTAssertEqual(
      urls(
        "https://a.b/c)https://d.e/f http://[::1]:8080/a https://example.org/search?a[0]=1"),
      [
        "https://a.b/c", "https://d.e/f", "http://[::1]:8080/a",
        "https://example.org/search?a[0]=1",
      ],
      "未対応の閉じ括弧で走査を打ち切り後続 URL を分離し、均衡した角括弧は保持する")
    XCTAssertEqual(
      urls("https://a.b/c_d_ https://a.b/c* https://a.b/c~ https://a.b/c&gt;"),
      ["https://a.b/c_d_", "https://a.b/c*", "https://a.b/c~", "https://a.b/c&gt"],
      "エディター面の links は Markdown デリミタや HTML 実体参照名を削らない")
  }

  func testLinkRangesAreUTF16OffsetsWithinTheLine() {
    let links = LinkDetector.links(in: "日本語 https://a.b/c 😀 file:///d/e", schemes: .all)
    XCTAssertEqual(
      links.map(\.range), [NSRange(location: 4, length: 13), NSRange(location: 21, length: 11)])
    XCTAssertEqual(
      urls("https://例.jp/パス"), ["https://例.jp/パス"],
      "非 ASCII 文字も符号化せず元記述文字列のまま返す")
  }

  func testJapaneseDelimitersCaseInsensitiveSchemesAndMailto() {
    let japanese =
      "参照（https://example.org/path）。「https://example.org/q」"
      + "とhttps://example.org/a、https://example.org/b（補足）"
    XCTAssertEqual(
      urls(japanese),
      [
        "https://example.org/path", "https://example.org/q",
        "https://example.org/a", "https://example.org/b",
      ])
    XCTAssertEqual(
      urls("https://ja.wikipedia.org/wiki/日本語 と (https://en.wikipedia.org/wiki/Foo_(bar))"),
      [
        "https://ja.wikipedia.org/wiki/日本語", "https://en.wikipedia.org/wiki/Foo_(bar)",
      ])
    let mixedSchemes =
      "HTTPS://example.org/path MAILTO:support@example.com "
      + "mailto:a@b.jp?subject=hi support@example.com "
      + "mailto:foo mailto:@b.com mailto:a@ mailto:?subject=a@b.com x-mailto:a@b.com"
    XCTAssertEqual(
      urls(mixedSchemes, schemes: [.web, .mailto]),
      [
        "HTTPS://example.org/path", "MAILTO:support@example.com", "mailto:a@b.jp?subject=hi",
      ])
    XCTAssertEqual(
      urls("FILE:///tmp/a.txt https://\u{0301}a file://\u{0301}/a", schemes: .all), [],
      "file:// は小文字固定とし、スキーム直後に結合文字が続く場合は検出しない")
    XCTAssertEqual(
      urls("mailto:support@example.com", schemes: .all), [],
      ".all 単独では既存の契約通り mailto: を検出しない")
    XCTAssertTrue(LinkDetector.mayContainLinks("MAILTO:a@b.com".utf16, schemes: [.web, .mailto]))
    XCTAssertTrue(LinkDetector.mayContainLinks("mmailto:a@b.com".utf16, schemes: .mailto))
    XCTAssertFalse(LinkDetector.mayContainLinks("http://example.org".utf16, schemes: .mailto))
    XCTAssertFalse(LinkDetector.mayContainLinks("mailto:a@b.com".utf16, schemes: .all))
    XCTAssertFalse(LinkDetector.mayContainLinks("https://example.org".utf16, schemes: []))
  }

  func testMailtoRecipientCommaSeparatesFollowingURLs() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    XCTAssertEqual(
      urls("mailto:help@example.com,https://example.org/a", schemes: schemes),
      ["mailto:help@example.com", "https://example.org/a"])
    XCTAssertEqual(
      urls("mailto:a@example.com,b@example.com", schemes: schemes),
      ["mailto:a@example.com,b@example.com"])
    XCTAssertEqual(
      urls("mailto:a@example.com,b@example.com.", schemes: schemes),
      ["mailto:a@example.com,b@example.com"])
    XCTAssertEqual(
      urls("mailto:a@example.com,b@example.com?subject=a;b", schemes: schemes),
      ["mailto:a@example.com,b@example.com?subject=a;b"])
    XCTAssertEqual(
      urls("mailto:a@example.com?body=https://example.org/a", schemes: schemes),
      ["mailto:a@example.com?body=https://example.org/a"])
    XCTAssertEqual(
      urls("mailto:a@example.com?body=x,https://example.org/a", schemes: schemes),
      ["mailto:a@example.com?body=x,https://example.org/a"])
    XCTAssertEqual(
      urls("mailto:a@example.com,mailto:b@example.com", schemes: schemes),
      ["mailto:a@example.com", "mailto:b@example.com"])
    XCTAssertEqual(
      urls("mailto:a@example.com,b@example.com,https://example.org/a", schemes: schemes),
      ["mailto:a@example.com,b@example.com", "https://example.org/a"])
    XCTAssertEqual(
      urls("mailto:a@example.com,file:///tmp/a.txt", schemes: schemes),
      ["mailto:a@example.com", "file:///tmp/a.txt"])
  }
}

extension DecorTests {
  func testMailtoRecipientBoundariesAndLinearScaling() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    XCTAssertEqual(
      urls("mailto:help@example.org,./docs/help.md", schemes: schemes),
      ["mailto:help@example.org"])
    XCTAssertEqual(
      urls("mailto:help@example.org;https://example.org/help", schemes: schemes),
      ["mailto:help@example.org", "https://example.org/help"])
    XCTAssertEqual(
      urls("mailto:help@example.org;./docs/help.md", schemes: schemes),
      ["mailto:help@example.org"])
    XCTAssertEqual(
      urls("mailto:help@example.org,https://user@example.org/a", schemes: schemes),
      ["mailto:help@example.org", "https://user@example.org/a"])
    XCTAssertEqual(
      urls("mailto:help@example.org,a@b.swift:12", schemes: schemes),
      ["mailto:help@example.org"])
    XCTAssertEqual(
      urls("mailto:help@example.org,", schemes: schemes),
      ["mailto:help@example.org"])
    XCTAssertEqual(
      urls(
        "mailto:a@b/c mailto:a@b@c mailto:a@b\\c mailto:a@b:12 mailto:,a@b.com",
        schemes: schemes),
      [])

    let manyRecipients =
      "mailto:" + Array(repeating: "a@example.com", count: 5_000).joined(separator: ",")
    XCTAssertEqual(urls(manyRecipients, schemes: schemes), [manyRecipients])
  }

  func testMailtoDomainLiteralsAndTrailingPunctuationLookahead() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    XCTAssertEqual(
      urls("mailto:user@%5BIPv6:2001:db8::1%5D", schemes: schemes),
      ["mailto:user@%5BIPv6:2001:db8::1%5D"])
    XCTAssertEqual(
      urls("mailto:user@[IPv6:2001:db8::1]", schemes: schemes),
      ["mailto:user@[IPv6:2001:db8::1]"])
    XCTAssertEqual(
      urls("mailto:a@example.com,user@%5BIPv6:2001:db8::1%5D?subject=hi", schemes: schemes),
      ["mailto:a@example.com,user@%5BIPv6:2001:db8::1%5D?subject=hi"])
    XCTAssertEqual(
      urls("mailto:user@%5bIPv6:2001:db8::1%5d", schemes: schemes),
      ["mailto:user@%5bIPv6:2001:db8::1%5d"])
    XCTAssertEqual(
      urls(
        "mailto:user@%5B%5D mailto:user@[] mailto:user@[IPv6:2001:db8::1]:12"
          + " mailto:user@%5BIPv6:2001:db8::1%5D:12",
        schemes: schemes),
      [])
    XCTAssertEqual(
      urls("mailto:help@example.org,bad@addr:?subject=hello", schemes: schemes),
      ["mailto:help@example.org"])
    XCTAssertEqual(
      urls("mailto:help@example.org,bad@addr:,foo", schemes: schemes),
      ["mailto:help@example.org,bad@addr"])
    XCTAssertEqual(
      urls("mailto:a@example.com,b@example.com.", schemes: schemes),
      ["mailto:a@example.com,b@example.com"])
    XCTAssertEqual(
      urls("mailto:a@example.com,b@example.com;https://example.org/a", schemes: schemes),
      ["mailto:a@example.com,b@example.com", "https://example.org/a"])
  }

  func testMailtoSinglePassBoundariesAndAdversarialScaling() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let trailingCases: [(String, [String])] = [
      ("'mailto:a@example.org,b@[127.0.0.1]', 次の項目", ["mailto:a@example.org,b@[127.0.0.1]"]),
      (
        "'mailto:a@example.org,b@[127.0.0.1]',c@example.org", ["mailto:a@example.org,b@[127.0.0.1]"]
      ),
      (
        "mailto:help@example.org,b@.,https://example.org",
        ["mailto:help@example.org", "https://example.org"]
      ),
      ("mailto:help@example.org,b@.,c@example.org", ["mailto:help@example.org"]),
      ("mailto:a@.", []),
      (
        "mailto:a@example.com,b@example.com.,https://example.org",
        ["mailto:a@example.com,b@example.com", "https://example.org"]
      ),
      (
        "mailto:a@example.com,b@example.com.,c@example.com",
        ["mailto:a@example.com,b@example.com.,c@example.com"]
      ),
      ("mailto:a@example.org,b@[127.0.0.1].,", ["mailto:a@example.org,b@[127.0.0.1]"]),
      ("mailto:a@example.org,b@example.org'?,next", ["mailto:a@example.org,b@example.org'?,next"]),
      ("mailto:a@(b,c@[127.0.0.1])", ["mailto:a@(b"]),
    ]
    for (input, expected) in trailingCases {
      XCTAssertEqual(urls(input, schemes: schemes), expected, input)
    }

    let expectedMany = Array(repeating: "mailto:a@b.com", count: 2_000)
    for separator in [",=", ",(", ",x@["] {
      let adversarial = expectedMany.joined(separator: separator)
      XCTAssertEqual(urls(adversarial, schemes: schemes), expectedMany, separator)
    }
  }

  func testFileURLBalancesFullwidthBracketsInPathOnlyWhileWebAndMailtoStop() {
    let balancedCases: [(String, [String])] = [
      ("file:///tmp/（…）/etc/hosts", ["file:///tmp/（…）/etc/hosts"]),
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
}
