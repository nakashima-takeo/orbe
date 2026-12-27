import XCTest

@testable import Orbe

@MainActor
final class HarnessMarkdownLinkTests: OrbeTestCase {
  func testPlainTextPaths() {
    let cases: [(String, [String])] = [
      ("詳細はSources/Foo.swift:42を参照", ["Sources/Foo.swift:42 → Sources/Foo.swift L42"]),
      ("範囲は a/b.swift#L3-L9 です", ["a/b.swift#L3-L9 → a/b.swift L3-L9"]),
      ("(docs/a.md)。", ["docs/a.md → docs/a.md"]),
      ("docs/、", ["docs/ → docs/"]),
      ("in docs/.", ["docs/ → docs/"]),
      ("docs/？", ["docs/ → docs/"]),
      ("場所:/abs/a.swift", ["/abs/a.swift → /abs/a.swift"]),
      (
        "file:///a/b%20c.md#L7 と x/y.md",
        ["file:///a/b%20c.md#L7 → /a/b c.md L7", "x/y.md → x/y.md"]
      ),
      ("docs/設計.md", []),
      ("本番.env", []),
      ("Sources/…/Foo.swift", []),
      ("docs/<name>.md", []),
      ("docs/... と docs/*強調*.md", []),
      ("docs/<!-- note -->a.md", ["docs/a.md → docs/a.md"]),
      ("docs/<!-- note -->", []),
      ("**<!-- note -->/abs/a.swift**", []),
      ("場所:<!-- note -->/abs/a.swift", ["/abs/a.swift → /abs/a.swift"]),
      ("docs/<!-- note -->*強調* と *強調*<!-- note -->.md", []),
      ("docs/`b` と `a`.md と docs/<!-- note -->`b`", []),
      ("前 <span class=\"v1.0\">x</span> 後", []),
      ("12:30 と 16:9 と 3/4", []),
      ("GET /users と /home/", []),
      ("file://remote/a.md と file:///a.md?x=1", []),
    ]
    for (text, expected) in cases {
      XCTAssertEqual(localPaths(in: text), expected, text)
    }
  }

  func testFormattedBoundaryPaths() throws {
    let comments = String(repeating: "<!-- c -->", count: 2_000)
    let cases: [(String, [String])] = [
      ("**Sources/<!-- note -->**…/Foo.swift", []),
      ("docs/…**<!-- note -->/etc/hosts**", []),
      ("**Sources/<!-- note -->**…**<!-- note -->/etc/hosts**", []),
      ("Sources/**[…]**/etc/hosts", []),
      ("**file:**//etc/hosts", []),
      ("See **docs/**. Next", ["docs/ → docs/"]),
      ("**Sources/\(comments)**\(comments)…/Foo.swift", []),
      ("docs/…\(comments)**\(comments)/etc/hosts**", []),
    ]
    for (text, expected) in cases {
      XCTAssertEqual(localPaths(in: text), expected, text)
    }

    let url = try XCTUnwrap(URL(string: "https://example.com.jp/releases"))
    XCTAssertEqual(
      HarnessMarkdown.blocks("https://example.com<!-- note -->.jp/releases"),
      [
        .paragraph(runs: [
          HarnessMarkdownInlineRun(
            "https://example.com.jp/releases",
            link: HarnessMarkdownLinkSpan(link: .web(url), id: 0))
        ])
      ])
  }

  func testInlineCodeAndExplicitDestinations() {
    let cases: [(String, [String])] = [
      ("`docs/設計 書.md:12`", ["docs/設計 書.md:12 → docs/設計 書.md L12"]),
      ("`file://localhost/a.md`", ["file://localhost/a.md → /a.md"]),
      ("`let x = 1`", []),
      ("`12:30`", []),
      ("`/users`", []),
      ("[一時](/tmp)", ["一時 → /tmp"]),
      ("[許諾](LICENSE)", ["許諾 → LICENSE"]),
      ("[設計](docs/%E8%A8%AD%E8%A8%88.md#L5)", ["設計 → docs/設計.md L5"]),
      ("[節](docs/a.md#表示)", ["節 → docs/a.md #表示"]),
      ("[節](docs/C%23.md)", ["節 → docs/C#.md"]),
      ("[型](/repo/C#/Program.cs)", ["型 → /repo/C#/Program.cs"]),
      ("[節](C#/a.md#表示)", ["節 → C#/a.md #表示"]),
      ("[実装](Sources/a.swift#load)", ["実装 → Sources/a.swift"]),
      ("[言語](docs/C#)", ["言語 → docs/C#"]),
      ("[節](#表示)", []),
      ("[外部](vscode://file/a.md)", []),
      ("[不正](file:///a.md#heading)", []),
      ("[`a/b.md`](https://example.com)", []),
      ("[不可視](docs/a%E2%80%AEb.md)", []),
    ]
    for (text, expected) in cases {
      XCTAssertEqual(localPaths(in: text), expected, text)
    }
  }

  func testBareMailtoDetectedAsWebLink() {
    XCTAssertEqual(
      webLinks(in: "https://example.org/a、mailto:user@example.com"),
      [
        "https://example.org/a → https://example.org/a",
        "mailto:user@example.com → mailto:user@example.com",
      ])
    XCTAssertEqual(localPaths(in: "https://example.org/a、mailto:user@example.com"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:user@example.com"),
      ["mailto:user@example.com → mailto:user@example.com"])
    XCTAssertEqual(localPaths(in: "mailto:user@example.com"), [])

    XCTAssertEqual(
      webLinks(in: "MAILTO:user@example.com?subject=hi"),
      ["MAILTO:user@example.com?subject=hi → MAILTO:user@example.com?subject=hi"])
    XCTAssertEqual(localPaths(in: "MAILTO:user@example.com?subject=hi"), [])

    XCTAssertEqual(webLinks(in: "mailto:user@example.com\u{200B}"), [])
    XCTAssertEqual(localPaths(in: "mailto:user@example.com\u{200B}"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:help@example.com,https://example.org/a"),
      [
        "mailto:help@example.com → mailto:help@example.com",
        "https://example.org/a → https://example.org/a",
      ])
    XCTAssertEqual(localPaths(in: "mailto:help@example.com,https://example.org/a"), [])
  }

  func testFileURLFragmentSuppressionAndValidDelimiters() {
    let cases: [(String, [String])] = [
      ("file:///tmp/（…）/etc/hosts", ["file:///tmp/（…）/etc/hosts → /tmp/（…）/etc/hosts"]),
      ("file:///tmp/（…）", ["file:///tmp/（…） → /tmp/（…）"]),
      ("file:///tmp/「省略」/etc/hosts", ["file:///tmp/「省略」/etc/hosts → /tmp/「省略」/etc/hosts"]),
      ("file:///tmp/dir（1）/etc/hosts", ["file:///tmp/dir（1）/etc/hosts → /tmp/dir（1）/etc/hosts"]),
      ("file:///etc/hosts（1）%2Ebak", ["file:///etc/hosts（1）%2Ebak → /etc/hosts（1）.bak"]),
      (
        "file:///etc/hosts（1）%2Ebak#L12",
        ["file:///etc/hosts（1）%2Ebak#L12 → /etc/hosts（1）.bak L12"]
      ),
      ("file:///etc/hosts（旧）#L12", ["file:///etc/hosts（旧）#L12 → /etc/hosts（旧） L12"]),
      (
        "file:///tmp/dir（1）-tmp（2）/etc/hosts",
        ["file:///tmp/dir（1）-tmp（2）/etc/hosts → /tmp/dir（1）-tmp（2）/etc/hosts"]
      ),
      ("file:///tmp/（…", ["file:///tmp/（… → /tmp/（…"]),
      ("file:///tmp/（.env", ["file:///tmp/（.env → /tmp/（.env"]),
      ("file:///tmp/（…）README.md", ["file:///tmp/（…）README.md → /tmp/（…）README.md"]),
      ("file:///Users/me/資料（確定）.pdf", ["file:///Users/me/資料（確定）.pdf → /Users/me/資料（確定）.pdf"]),
      (
        "参照（file:///tmp/（…）/etc/hosts）。",
        ["file:///tmp/（…）/etc/hosts → /tmp/（…）/etc/hosts"]
      ),
      (
        "file://localhost/tmp/（…）/etc/hosts",
        ["file://localhost/tmp/（…）/etc/hosts → /tmp/（…）/etc/hosts"]
      ),
      ("参照（file:///tmp/a.swift）。", ["file:///tmp/a.swift → /tmp/a.swift"]),
      ("参照（file:///tmp/）。", ["file:///tmp/ → /tmp/"]),
      ("＂file:///tmp/a.swift＂", ["file:///tmp/a.swift → /tmp/a.swift"]),
      ("“file:///tmp/a.swift”", ["file:///tmp/a.swift → /tmp/a.swift"]),
      ("＜file:///tmp/a.swift＞", ["file:///tmp/a.swift → /tmp/a.swift"]),
      ("file:///tmp/a.swift （メモ）", ["file:///tmp/a.swift → /tmp/a.swift"]),
      (
        "file:///tmp/a.swift、/etc/hosts",
        ["file:///tmp/a.swift → /tmp/a.swift", "/etc/hosts → /etc/hosts"]
      ),
      ("file:///tmp/a.swift#L10-L20", ["file:///tmp/a.swift#L10-L20 → /tmp/a.swift L10-L20"]),
      (
        "file:///tmp/（…）、/etc/hosts",
        ["file:///tmp/（…） → /tmp/（…）", "/etc/hosts → /etc/hosts"]
      ),
      (
        "file:///tmp/（…）/etc/hosts、/var/log/a.log",
        [
          "file:///tmp/（…）/etc/hosts → /tmp/（…）/etc/hosts",
          "/var/log/a.log → /var/log/a.log",
        ]
      ),
      (
        "file:///tmp/a.swift（参照: file:///var/b.swift）",
        ["file:///tmp/a.swift（参照 → /tmp/a.swift（参照", "file:///var/b.swift → /var/b.swift"]
      ),
      ("`file:///etc/hosts（1）%2Ebak`", ["file:///etc/hosts（1）%2Ebak → /etc/hosts（1）.bak"]),
      ("[資料](file:///Users/me/資料（確定）.pdf)", ["資料 → /Users/me/資料（確定）.pdf"]),
    ]
    for (text, expected) in cases {
      XCTAssertEqual(localPaths(in: text), expected, text)
    }
  }

  func testFileURLNoteBracketsAndFollowingLinks() {
    let mixed = "https://example.org/a、file:///tmp/a.swift"
    XCTAssertEqual(webLinks(in: mixed), ["https://example.org/a → https://example.org/a"])
    XCTAssertEqual(localPaths(in: mixed), ["file:///tmp/a.swift → /tmp/a.swift"])

    let trailingWeb = "file:///tmp/（…）/etc/hosts、https://example.org/a"
    XCTAssertEqual(webLinks(in: trailingWeb), ["https://example.org/a → https://example.org/a"])
    XCTAssertEqual(
      localPaths(in: trailingWeb), ["file:///tmp/（…）/etc/hosts → /tmp/（…）/etc/hosts"])

    let notedWeb = "file:///tmp/a.swift（参照: https://example.org/a）"
    XCTAssertEqual(webLinks(in: notedWeb), ["https://example.org/a → https://example.org/a"])
    XCTAssertEqual(localPaths(in: notedWeb), ["file:///tmp/a.swift（参照 → /tmp/a.swift（参照"])

    let notedDirWeb = "file:///tmp/（参照: https://example.org/a）"
    XCTAssertEqual(webLinks(in: notedDirWeb), ["https://example.org/a → https://example.org/a"])
    XCTAssertEqual(localPaths(in: notedDirWeb), ["file:///tmp/（参照 → /tmp/（参照"])

    let unclosedNotedDirWeb = "file:///tmp/（参照: https://example.org/a"
    XCTAssertEqual(
      webLinks(in: unclosedNotedDirWeb), ["https://example.org/a → https://example.org/a"])
    XCTAssertEqual(localPaths(in: unclosedNotedDirWeb), ["file:///tmp/（参照 → /tmp/（参照"])

    let spacedNoteWeb = "file:///etc/hosts （メモ）(https://example.org/a)"
    XCTAssertEqual(webLinks(in: spacedNoteWeb), ["https://example.org/a → https://example.org/a"])
    XCTAssertEqual(localPaths(in: spacedNoteWeb), ["file:///etc/hosts → /etc/hosts"])

    let deeplyNested =
      "file:///tmp/" + String(repeating: "（", count: 2_000) + "a.swift"
      + String(repeating: "）", count: 2_000)
    XCTAssertEqual(localPaths(in: deeplyNested).count, 1)

    let manySeparated = String(repeating: "file:///tmp/a（1）.swift ", count: 2_000)
    XCTAssertEqual(localPaths(in: manySeparated).count, 2_000)
  }

  func webLinks(in markdown: String) -> [String] {
    guard case .paragraph(let runs)? = HarnessMarkdown.blocks(markdown).first else { return [] }
    return runs.compactMap { run in
      guard case .web(let url)? = run.link?.link else { return nil }
      return "\(run.text) → \(url.absoluteString)"
    }
  }

  func localPaths(in markdown: String) -> [String] {
    guard case .paragraph(let runs)? = HarnessMarkdown.blocks(markdown).first else { return [] }
    return runs.compactMap { run in
      guard case .localPath(let reference)? = run.link?.link else { return nil }
      let position =
        switch reference.position {
        case .pointed(.file(let lines)): " \(lines.fragment)"
        case .heading(let heading): " #\(heading)"
        case nil: ""
        case let other?: " \(other)"
        }
      return "\(run.text) → \(reference.path)\(position)"
    }
  }
}

extension HarnessMarkdownLinkTests {
  func testMailtoSeparatesFollowingLocalPathAndWebLink() {
    XCTAssertEqual(
      webLinks(in: "mailto:help@example.org,./docs/help.md"),
      ["mailto:help@example.org → mailto:help@example.org"])
    XCTAssertEqual(
      localPaths(in: "mailto:help@example.org,./docs/help.md"),
      ["./docs/help.md → ./docs/help.md"])

    XCTAssertEqual(
      webLinks(in: "mailto:help@example.org;https://example.org/help"),
      [
        "mailto:help@example.org → mailto:help@example.org",
        "https://example.org/help → https://example.org/help",
      ])
    XCTAssertEqual(localPaths(in: "mailto:help@example.org;https://example.org/help"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:help@example.org;./docs/help.md"),
      ["mailto:help@example.org → mailto:help@example.org"])
    XCTAssertEqual(
      localPaths(in: "mailto:help@example.org;./docs/help.md"),
      ["./docs/help.md → ./docs/help.md"])

    XCTAssertEqual(
      webLinks(in: "mailto:help@example.org,bad@addr:?subject=hello"),
      ["mailto:help@example.org → mailto:help@example.org"])
    XCTAssertEqual(localPaths(in: "mailto:help@example.org,bad@addr:?subject=hello"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:user@%5BIPv6:2001:db8::1%5D"),
      ["mailto:user@%5BIPv6:2001:db8::1%5D → mailto:user@%5BIPv6:2001:db8::1%5D"])
    XCTAssertEqual(localPaths(in: "mailto:user@%5BIPv6:2001:db8::1%5D"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:a@example.com,user@%5BIPv6:2001:db8::1%5D?subject=hi"),
      [
        "mailto:a@example.com,user@%5BIPv6:2001:db8::1%5D?subject=hi"
          + " → mailto:a@example.com,user@%5BIPv6:2001:db8::1%5D?subject=hi"
      ])
    XCTAssertEqual(
      localPaths(in: "mailto:a@example.com,user@%5BIPv6:2001:db8::1%5D?subject=hi"), [])

    XCTAssertEqual(
      webLinks(in: "'mailto:a@example.org,b@[127.0.0.1]', 次の項目"),
      ["mailto:a@example.org,b@[127.0.0.1] → mailto:a@example.org,b@%5B127.0.0.1%5D"])
    XCTAssertEqual(localPaths(in: "'mailto:a@example.org,b@[127.0.0.1]', 次の項目"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:help@example.org,b@.,https://example.org"),
      [
        "mailto:help@example.org → mailto:help@example.org",
        "https://example.org → https://example.org",
      ])
    XCTAssertEqual(localPaths(in: "mailto:help@example.org,b@.,https://example.org"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:a@example.org,b@example.org: 詳細"),
      ["mailto:a@example.org,b@example.org → mailto:a@example.org,b@example.org"])
    XCTAssertEqual(localPaths(in: "mailto:a@example.org,b@example.org: 詳細"), [])
  }

  func testFileURLFragmentNoteBracketsAndPercentDecodingConsistency() {
    let cases: [(String, [String])] = [
      ("file:///tmp/a.swift#L12（定義）", ["file:///tmp/a.swift#L12 → /tmp/a.swift L12"]),
      (
        "file:///tmp/a（1）.swift#L12（定義）",
        ["file:///tmp/a（1）.swift#L12 → /tmp/a（1）.swift L12"]
      ),
      ("file:///tmp/資料.txt%23L12", ["file:///tmp/資料.txt%23L12 → /tmp/資料.txt#L12"]),
      ("file:///tmp/a.txt%23L12", ["file:///tmp/a.txt%23L12 → /tmp/a.txt#L12"]),
      ("file:///tmp/資料.txt%3A12", ["file:///tmp/資料.txt%3A12 → /tmp/資料.txt:12"]),
      ("file:///tmp/資料.txt:12", ["file:///tmp/資料.txt:12 → /tmp/資料.txt L12"]),
      ("file:///tmp/資料%2Fnotes.txt", ["file:///tmp/資料%2Fnotes.txt → /tmp/資料%2Fnotes.txt"]),
      ("file:///tmp/a%2Fb.txt", ["file:///tmp/a%2Fb.txt → /tmp/a%2Fb.txt"]),
      (
        "file:///tmp/資料%2Fnotes.txt:12",
        ["file:///tmp/資料%2Fnotes.txt:12 → /tmp/資料%2Fnotes.txt L12"]
      ),
      ("file:///tmp/a%FFb.txt", []),
      ("`file:///tmp/資料.txt%23L12`", ["file:///tmp/資料.txt%23L12 → /tmp/資料.txt#L12"]),
      (
        "`file:///tmp/資料%2Fnotes.txt:12`",
        ["file:///tmp/資料%2Fnotes.txt:12 → /tmp/資料%2Fnotes.txt L12"]
      ),
      ("[資料](file:///tmp/資料.txt%23L12)", ["資料 → /tmp/資料.txt#L12"]),
      ("[資料](file:///tmp/資料%2Fnotes.txt)", ["資料 → /tmp/資料%2Fnotes.txt"]),
      ("[資料](file:///tmp/資料.txt:12)", ["資料 → /tmp/資料.txt L12"]),
      ("[不正](file:///tmp/a%FFb.txt)", []),
      ("file:///tmp/a%00.txt", []),
      ("file:///tmp/資料%00.txt", []),
      ("file:///tmp/a%00.txt#L12", []),
      ("file:///tmp/a%25%00.txt", []),
      ("`file:///tmp/a%00.txt`", []),
      ("[不正](file:///tmp/a%00.txt)", []),
      ("file:///tmp/a%2500.txt", ["file:///tmp/a%2500.txt → /tmp/a%00.txt"]),
      ("`file:///tmp/a%2500.txt`", ["file:///tmp/a%2500.txt → /tmp/a%00.txt"]),
      ("[資料](file:///tmp/a%2500.txt)", ["資料 → /tmp/a%00.txt"]),
    ]
    for (text, expected) in cases {
      XCTAssertEqual(localPaths(in: text), expected, text)
    }
  }

  func testFileURLBracketPunctuationAndUnsafePercentDecoding() {
    let cases: [(String, [String])] = [
      ("file:///tmp/（A、B）/etc/hosts", ["file:///tmp/（A、B）/etc/hosts → /tmp/（A、B）/etc/hosts"]),
      ("file:///tmp/（旧：1）/etc/hosts", ["file:///tmp/（旧：1）/etc/hosts → /tmp/（旧：1）/etc/hosts"]),
      ("file://（例：file:///tmp/a.txt）", ["file:///tmp/a.txt → /tmp/a.txt"]),
      ("file://の利用例「file:///tmp/a.txt」", ["file:///tmp/a.txt → /tmp/a.txt"]),
      ("file://の利用例「file://server」「file:///tmp/a.txt」", ["file:///tmp/a.txt → /tmp/a.txt"]),
      ("file://（例:file:///tmp/a.txt）", ["file:///tmp/a.txt → /tmp/a.txt"]),
      ("file:///tmp/（A、B）%09x.txt", []),
      (
        "file:///tmp/（A、B）/etc/hosts、/var/log/a.log",
        [
          "file:///tmp/（A、B）/etc/hosts → /tmp/（A、B）/etc/hosts",
          "/var/log/a.log → /var/log/a.log",
        ]
      ),
      ("file:///tmp/a%E2%80%AEb.txt", []),
      ("file:///tmp/a%E2%80%AEb.txt:12", []),
      ("file:///tmp/a%00.txt", []),
      ("file:///tmp/a%00.txt:12", []),
      ("file:///tmp/a%2500.txt", ["file:///tmp/a%2500.txt → /tmp/a%00.txt"]),
      ("file:///tmp/a%2500.txt:12", ["file:///tmp/a%2500.txt:12 → /tmp/a%00.txt L12"]),
    ]
    for (text, expected) in cases {
      XCTAssertEqual(localPaths(in: text), expected, text)
    }

    let nestedWebNote = "file://の例「file://localhost」と「https://example.org」"
    XCTAssertEqual(webLinks(in: nestedWebNote), ["https://example.org → https://example.org"])
    XCTAssertEqual(localPaths(in: nestedWebNote), [])

    let remoteBracketCases = [
      "file://remote（検証）/etc/hosts",
      "file://（ホスト名）/etc/hosts",
      "file://remote（検証）/docs/a.html?next=https://example.org",
      "file://test\u{0D4E}/（A、B）/etc/hosts",
    ]
    for text in remoteBracketCases {
      XCTAssertEqual(localPaths(in: text), [], text)
      XCTAssertEqual(webLinks(in: text), [], text)
    }
  }
}
