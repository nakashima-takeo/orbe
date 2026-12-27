import XCTest

@testable import Orbe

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

  func testMailtoRewindsOpenBracketsAndPreservesMailtoDomain() {
    XCTAssertEqual(
      webLinks(in: "mailto:help@example.org(https://example.org/help)"),
      [
        "mailto:help@example.org → mailto:help@example.org",
        "https://example.org/help → https://example.org/help",
      ])
    XCTAssertEqual(localPaths(in: "mailto:help@example.org(https://example.org/help)"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:a@example.org,admin@mailto: 詳細"),
      ["mailto:a@example.org,admin@mailto → mailto:a@example.org,admin@mailto"])
    XCTAssertEqual(localPaths(in: "mailto:a@example.org,admin@mailto: 詳細"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:help@example.org:mailto:!ops@example.org"),
      [
        "mailto:help@example.org → mailto:help@example.org",
        "mailto:!ops@example.org → mailto:!ops@example.org",
      ])
    XCTAssertEqual(localPaths(in: "mailto:help@example.org:mailto:!ops@example.org"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:help@example.org!mailto: 詳細"),
      ["mailto:help@example.org → mailto:help@example.org"])
    XCTAssertEqual(localPaths(in: "mailto:help@example.org!mailto: 詳細"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:a@example.org,admin@mailto:! 詳細"),
      ["mailto:a@example.org,admin@mailto → mailto:a@example.org,admin@mailto"])
    XCTAssertEqual(localPaths(in: "mailto:a@example.org,admin@mailto:! 詳細"), [])

    XCTAssertEqual(
      webLinks(in: "mailto:admin@社内mailto: 詳細"),
      ["mailto:admin@社内mailto → mailto:admin@%E7%A4%BE%E5%86%85mailto"])
    XCTAssertEqual(localPaths(in: "mailto:admin@社内mailto: 詳細"), [])
  }

  func testMailtoPrefixNoteStopsBeforeFollowingScheme() {
    let webNote = "mailto:の説明はhttps://example.org/docs"
    XCTAssertEqual(
      webLinks(in: webNote), ["https://example.org/docs → https://example.org/docs"])
    XCTAssertEqual(localPaths(in: webNote), [])

    let remoteFileNote = "mailto:の例:file://remote（検証）/etc/hosts"
    XCTAssertEqual(webLinks(in: remoteFileNote), [])
    XCTAssertEqual(localPaths(in: remoteFileNote), [])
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

    let hostColonNote = "file://（例：/tmp/a）と「https://example.org」"
    XCTAssertEqual(webLinks(in: hostColonNote), ["https://example.org → https://example.org"])
    XCTAssertEqual(localPaths(in: hostColonNote), ["/tmp/a → /tmp/a"])

    let remoteBracketCases = [
      "file://remote（検証）/etc/hosts",
      "file://remote（東京、大阪）/etc/hosts",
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
