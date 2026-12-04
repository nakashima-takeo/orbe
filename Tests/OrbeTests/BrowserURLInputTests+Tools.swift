import Foundation
import XCTest

@testable import Orbe

/// URL 欄・新タブ入力欄の共通解決（遷移・Google 検索・危険スキーム遮断）、
/// クリーン URL コピー（追跡パラメータ除去）、および表示倍率用ホストキー正規化を守る。
///
/// 壊れると何が起きるか。一般語句から Google 検索できなくなる、危険スキームが外部検索エンジンへ
/// 送信される、URL コピー時に追跡パラメータが残る／機能パラメータやフラグメントが壊れる、
/// あるいは既定ポートと非既定ポートで表示倍率キーが分裂する。
extension BrowserURLInputTests {
  /// 明示 HTTP(S) のポート 0・範囲外ポートを拒否し、スキーム省略 URL のクエリ内 `://` は正常に解決する。
  func testResolveAndValidationHandlePortBoundsAndEmbeddedSchemeInQuery() {
    for invalid in ["http://example.com:0", "https://example.com:65536", "http://[::1]:0"] {
      XCTAssertFalse(
        BrowserURLInput.isValidHTTPNavigationURL(URL(string: invalid)),
        "範囲外ポートの HTTP(S) URL は拒否する: \(invalid)")
      XCTAssertEqual(
        BrowserURLInput.resolveInput(invalid), .rejected, "resolveInput でも拒否: \(invalid)")
    }

    XCTAssertEqual(
      BrowserURLInput.resolveInput("example.com/cb?next=https://target.example/a"),
      .navigate(URL(string: "https://example.com/cb?next=https://target.example/a")!),
      "クエリ値に :// を含むスキーム省略 URL は検索へ落とさず直接遷移する")
    XCTAssertEqual(
      BrowserURLInput.resolveInput("localhost:5173/auth?redirect=http://127.0.0.1:3000/done"),
      .navigate(URL(string: "http://localhost:5173/auth?redirect=http://127.0.0.1:3000/done")!))
  }

  /// `resolveInput` は有効な URL を遷移、通常語句や自然文を Google 検索、非 HTTP(S) や危険スキームを拒否へ振り分ける。
  func testResolveInputClassifiesNavigationSearchAndBlockedSchemes() throws {
    // 直接遷移
    XCTAssertEqual(
      BrowserURLInput.resolveInput("  localhost:5173/app "),
      .navigate(URL(string: "http://localhost:5173/app")!))
    XCTAssertEqual(
      BrowserURLInput.resolveInput("docs.orbe.dev/guide"),
      .navigate(URL(string: "https://docs.orbe.dev/guide")!))

    // Google 検索（裸語・複数語・自然文のコロン・特殊文字含むクエリ）
    struct SearchCase {
      let input: String
      let query: String
      let encoded: String
    }
    let searchCases: [SearchCase] = [
      .init(input: "orbe", query: "orbe", encoded: "orbe"),
      .init(
        input: "  swift async await  ", query: "swift async await",
        encoded: "swift%20async%20await"),
      .init(
        input: "Error: 404 not found", query: "Error: 404 not found",
        encoded: "Error:%20404%20not%20found"),
      .init(
        input: "c++ & a=b#c%20日本語", query: "c++ & a=b#c%20日本語",
        encoded: "c%2B%2B%20%26%20a%3Db%23c%2520%E6%97%A5%E6%9C%AC%E8%AA%9E"),
    ]
    for item in searchCases {
      guard case .search(let url, let query) = BrowserURLInput.resolveInput(item.input) else {
        return XCTFail("Google 検索へ解決されるべき入力: \(item.input)")
      }
      XCTAssertEqual(query, item.query)
      XCTAssertEqual(url.absoluteString, "https://www.google.com/search?q=\(item.encoded)")
    }
    XCTAssertNil(BrowserURLInput.searchURL(for: "  \t\n "))

    // 危険・予約スキーム（空白込み・大文字混在含む）と非 HTTP スキームは検索へ流さず拒否
    let rejected = [
      "", "   ",
      "ftp://example.com/file", "file:///etc/passwd", "custom://open",
      "http://example.com/a b", "https://",
      "javascript:alert(1)", "JAVASCRIPT: alert(1)", "data:text/html,<h1>x</h1>",
      "file: /etc/passwd", "vbscript:msgbox(1)", "blob:https://example.com/id",
      "about:blank", "mailto:user@example.com", "tel:+819012345678",
      "view-source:https://example.com", "chrome:settings", "safari:prefs", "webkit:debug",
      "orbe:open", "site:github.com", "example.com:99999",
    ]
    for input in rejected {
      XCTAssertEqual(
        BrowserURLInput.resolveInput(input), .rejected,
        "危険・非 HTTP スキームや不正入力は検索へ流さず拒否する: \(input)")
    }
  }

  /// クリーン URL コピーは追跡パラメータのみ除去し、機能パラメータ・元エンコーディング・フラグメントを維持する。
  func testCleanURLForCopyStripsTrackingParametersAndPreservesFunctionalParts() throws {
    // 接頭辞・完全一致・大文字・パーセントエンコード済みキー名を除去し、機能パラメータとフラグメントは維持
    let mixedRaw =
      "https://example.com/watch?v=abc%2B1&UTM_SOURCE=x&fbclid=1"
      + "&%75tm_medium=y&pk_kwd=z&si=9&ref=nav&site=keep"
      + "&my_utm_source=keep#t=30&utm_source=frag"
    let mixed = try XCTUnwrap(URL(string: mixedRaw))
    XCTAssertEqual(
      BrowserURLInput.cleanURLForCopy(mixed).absoluteString,
      "https://example.com/watch?v=abc%2B1&ref=nav&site=keep"
        + "&my_utm_source=keep#t=30&utm_source=frag")

    // 全クエリが追跡パラメータなら `?` も消去し、フラグメントは残す
    let allTracking = try XCTUnwrap(
      URL(string: "https://example.com/post?utm_campaign=a&gclid=b&mc_eid=c#section-2"))
    XCTAssertEqual(
      BrowserURLInput.cleanURLForCopy(allTracking).absoluteString,
      "https://example.com/post#section-2")

    let allTrackingNoFragment = try XCTUnwrap(
      URL(string: "https://example.com/post?fbclid=123&yclid=456"))
    XCTAssertEqual(
      BrowserURLInput.cleanURLForCopy(allTrackingNoFragment).absoluteString,
      "https://example.com/post")

    // 追跡パラメータ 0 件なら元の URL をそのまま返す（元のエンコーディングや空値も不変）
    let clean = try XCTUnwrap(URL(string: "https://example.com/search?q=a+b&flag&k=%2F"))
    XCTAssertEqual(BrowserURLInput.cleanURLForCopy(clean).absoluteString, clean.absoluteString)

    // 認証情報（user:password@）は追跡パラメータの有無や非 ASCII パーセントエンコードに関わらず除去する。
    let credOnly = try XCTUnwrap(URL(string: "https://alice:secret@example.com/private?k=%2F"))
    XCTAssertEqual(
      BrowserURLInput.cleanURLForCopy(credOnly).absoluteString,
      "https://example.com/private?k=%2F")
    XCTAssertEqual(
      BrowserURLInput.display(credOnly)?.raw, "https://example.com/private?k=%2F")

    let nonUTF8User = try XCTUnwrap(URL(string: "https://caf%E9@example.com/p"))
    XCTAssertEqual(
      BrowserURLInput.strippingCredentials(nonUTF8User).absoluteString, "https://example.com/p",
      "不正 UTF-8 バイト列を含む percentEncodedUser も確実に除去する")
    let nonUTF8Pass = try XCTUnwrap(URL(string: "https://:caf%E9@example.com/p"))
    XCTAssertEqual(
      BrowserURLInput.strippingCredentials(nonUTF8Pass).absoluteString, "https://example.com/p",
      "不正 UTF-8 バイト列を含む percentEncodedPassword も確実に除去する")
    let encodedNoCred = try XCTUnwrap(URL(string: "https://example.com/a%2fb?x=%2B1"))
    XCTAssertEqual(
      BrowserURLInput.strippingCredentials(encodedNoCred).absoluteString,
      encodedNoCred.absoluteString, "認証情報を持たない URL はエンコーディングを一切変えずそのまま返す")

    let credWithTracking = try XCTUnwrap(
      URL(string: "https://user:pass@example.com/p?utm_source=x&id=42#top"))
    XCTAssertEqual(
      BrowserURLInput.cleanURLForCopy(credWithTracking).absoluteString,
      "https://example.com/p?id=42#top")
  }

  /// IPv6 リテラルが RFC 5952 正準文字列へ統一され冪等であること、およびオーバーフローポート拒否と空ポート許可を守る。
  func testIPv6CanonicalizationAndPortBoundaryValidation() throws {
    XCTAssertEqual(BrowserURLInput.normalizeDomain("0:0:0:0:0:0:0:1"), "::1")
    XCTAssertEqual(BrowserURLInput.normalizeDomain("[0:0:0:0:0:0:0:1]"), "::1")
    XCTAssertEqual(
      BrowserURLInput.normalizeDomain("2001:0db8:0000:0000:0000:0000:0000:0001"), "2001:db8::1")
    XCTAssertEqual(
      BrowserURLInput.normalizeDomain("::ffff:7f00:1"),
      BrowserURLInput.normalizeDomain("::ffff:127.0.0.1"))
    XCTAssertEqual(BrowserURLInput.normalizeDomain("[FE80:0000::1%en0]"), "fe80::1%en0")
    for raw in [
      "0:0:0:0:0:0:0:1", "2001:0db8::0001", "::ffff:7f00:1", "::ffff:127.0.0.1", "fe80:0::1%en0",
    ] {
      let once = BrowserURLInput.normalizeDomain(raw)
      XCTAssertFalse(once.isEmpty)
      XCTAssertEqual(BrowserURLInput.normalizeDomain(once), once, "正規化は不動点: \(raw)")
    }

    // オーバーフローポートは拒否し、空ポートは許可する（URL 構築成功を前提として検証）。
    let overflowURL = try XCTUnwrap(URL(string: "http://example.com:99999999999999999999/"))
    XCTAssertNil(BrowserURLInput.normalizedHost(for: overflowURL))
    let overRangeURL = try XCTUnwrap(URL(string: "http://example.com:65536/"))
    XCTAssertNil(BrowserURLInput.normalizedHost(for: overRangeURL))
    let zeroPortURL = try XCTUnwrap(URL(string: "http://example.com:0/"))
    XCTAssertNil(BrowserURLInput.normalizedHost(for: zeroPortURL))
    XCTAssertEqual(BrowserURLInput.normalizedHost(for: URL(string: "http://[::1]:/")), "::1")
    XCTAssertEqual(
      BrowserURLInput.normalizedHost(for: URL(string: "http://[0:0:0:0:0:0:0:1]:8080/")), "::1")
  }

  /// 表示倍率ホストキーは HTTP(S) のみ受理し、小文字正規化・末尾ドット除去・IPv6 角括弧付与・
  /// 既定ポート省略を行い、結果が常に `normalizeSiteHostKey` の不動点になる。
  func testSiteHostKeyNormalizesHostIPv6AndDefaultPorts() {
    let cases: [(raw: String, expected: String?)] = [
      ("https://Example.COM/path", "example.com"),
      ("https://Example.COM./path", "example.com"),
      ("http://Example.COM:80/path", "example.com"),
      ("https://Example.COM.:443/path", "example.com"),
      ("http://Example.COM.:8080/path", "example.com:8080"),
      ("http://Example.COM:443/path", "example.com:443"),
      ("https://Example.COM:80/path", "example.com:80"),
      ("http://localhost:5173/app", "localhost:5173"),
      ("http://[::1]:80/app", "[::1]"),
      ("http://[::1]:3000/app", "[::1]:3000"),
      ("https://[2001:DB8::1]:443/", "[2001:db8::1]"),
      ("https://[fe80::1%25en0]:8443/", "[fe80::1%en0]:8443"),
      ("file:///etc/hosts", nil),
      ("about:blank", nil),
      ("http://example.com:0/", nil),
      ("https://./", nil),
      ("https://.example.com/", nil),
      ("https://example.com%20/", nil),
      ("https://a..b.com/", nil),
    ]
    for (raw, expected) in cases {
      let actual = BrowserURLInput.siteHostKey(for: URL(string: raw))
      XCTAssertEqual(actual, expected, "入力: \(raw)")
      if let expected {
        XCTAssertEqual(
          BrowserURLInput.normalizeSiteHostKey(expected), expected,
          "siteHostKey の出力は normalizeSiteHostKey の不動点である: \(raw)")
      }
    }
    XCTAssertNil(BrowserURLInput.siteHostKey(for: nil))
  }

  /// `normalizeSiteHostKey` はポート付きホスト・末尾ドット・IPv6 を冪等正規化し、前後空白や不正形式を拒否する。
  func testNormalizeSiteHostKeyEnforcesIdempotencyPortsIPv6AndRejectsMalformed() {
    let validCases: [(raw: String, expected: String)] = [
      ("Example.COM.", "example.com"),
      ("Example.COM.:8080", "example.com:8080"),
      ("localhost.:5173", "localhost:5173"),
      ("example.com:080", "example.com:80"),
      ("[::1]", "[::1]"),
      ("::1", "[::1]"),
      ("2001:DB8::1", "[2001:db8::1]"),
      ("[2001:DB8::1]:8443", "[2001:db8::1]:8443"),
      ("[fe80::1%en0]:3000", "[fe80::1%en0]:3000"),
    ]
    for (raw, expected) in validCases {
      let normalized = BrowserURLInput.normalizeSiteHostKey(raw)
      XCTAssertEqual(normalized, expected, "入力: \(raw)")
      XCTAssertEqual(
        BrowserURLInput.normalizeSiteHostKey(normalized), normalized, "冪等である: \(raw)")
    }

    let invalid = [
      "", "   ", " example.com", " localhost:5173 ", ".example.com", ".localhost:5173",
      "example.com..", "localhost..:5173", "example.com:0", "example.com:65536",
      "example.com:abc", "example.com:", "[::1]:0", "[::1]:65536", "[::1]extra",
      "[example.com]:8080", "example.com[1]", "[::1", "https://example.com",
    ]
    for raw in invalid {
      XCTAssertEqual(
        BrowserURLInput.normalizeSiteHostKey(raw), "", "不正キーは空文字で拒否する: \(raw)")
    }
  }
}
