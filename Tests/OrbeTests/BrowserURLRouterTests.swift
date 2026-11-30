import Foundation
import XCTest

@testable import Orbe

/// `BrowserURLInput` のポート無しドメイン正規化と共通 `BrowserURLRouter` の振り分け規則を守る。
final class BrowserURLRouterTests: OrbeTestCase {
  func testNormalizeDomainAndNormalizedHost() {
    XCTAssertEqual(BrowserURLInput.normalizeDomain("  Example.COM.  "), "example.com")
    XCTAssertEqual(BrowserURLInput.normalizeDomain(".sub.example.com.."), "sub.example.com")
    XCTAssertEqual(BrowserURLInput.normalizeDomain("[::1]"), "::1")
    XCTAssertEqual(BrowserURLInput.normalizeDomain("..."), "")

    XCTAssertEqual(
      BrowserURLInput.normalizedHost(for: URL(string: "https://Docs.Orbe.dev:8443/guide?a=1")),
      "docs.orbe.dev")
    XCTAssertEqual(
      BrowserURLInput.normalizedHost(for: URL(string: "http://[::1]:5173/")),
      "::1")
    XCTAssertNil(BrowserURLInput.normalizedHost(for: URL(string: "mailto:user@example.com")))
    XCTAssertNil(BrowserURLInput.normalizedHost(for: URL(string: "file:///tmp/index.html")))
    XCTAssertNil(BrowserURLInput.normalizedHost(for: URL(string: "javascript:alert(1)")))

    // BrowserSiteDataMatcher も同じ正規化規則を共有する。
    XCTAssertEqual(
      BrowserSiteDataMatcher.targetHost(for: URL(string: "https://WWW.Netflix.COM:443/browse")),
      "www.netflix.com")
  }

  /// `normalizeDomain` は常に冪等であり、ポート付き・括弧不整合・空白／制御文字／URI 区切り文字・
  /// 連続ドットを拒否する。また `isValidHTTPNavigationURL` は `normalizedHost(for:) != nil` と完全一致する。
  func testNormalizeDomainIdempotencyAndStrictHostValidation() {
    let validCases: [(raw: String, expected: String)] = [
      ("  Example.COM.  ", "example.com"),
      ("..sub.example.com..", "sub.example.com"),
      ("[::1]", "::1"),
      ("::1", "::1"),
      ("[2001:DB8::1]", "2001:db8::1"),
      ("[::ffff:127.0.0.1]", "::ffff:127.0.0.1"),
      ("[fe80::1%en0]", "fe80::1%en0"),
      ("fe80::1%en0", "fe80::1%en0"),
      ("127.0.0.1", "127.0.0.1"),
      ("localhost", "localhost"),
      ("日本語.jp", "日本語.jp"),
      ("München.de", "münchen.de"),
      ("my_service.local", "my_service.local"),
    ]
    for (raw, expected) in validCases {
      let once = BrowserURLInput.normalizeDomain(raw)
      XCTAssertEqual(once, expected, "入力: \(raw)")
      XCTAssertEqual(
        BrowserURLInput.normalizeDomain(once), once, "normalizeDomain は冪等であること: \(raw)")
    }

    let invalidCases = [
      "", "   ", ".", "..", "...",
      "[[::1]]", ".[::1].", ".::1", "::1.",
      "[ example.com ]", "[   ]", "[]", "[::1]:8080", "[ ::1 ]", "[example.com]",
      "[::1%en0.]", "::1%en 0", "::1%en/0", "::1%", "::1%%en0", "::1\0abc",
      "example.com:8080", "127.0.0.1:8080", "https://example.com", "http://[::1]",
      "a b", "a\nb", "a\tb", "a\u{3000}b",
      "a/b", "a?b", "a#b", "user@example.com", "a\\b", "a..b.com",
      "ex\u{202E}ample.com", "ex\u{200B}ample.com", "[\u{0301}::1]",
    ]
    for raw in invalidCases {
      let once = BrowserURLInput.normalizeDomain(raw)
      XCTAssertEqual(once, "", "不正ホストは空文字で拒否する: \(String(reflecting: raw))")
      XCTAssertEqual(BrowserURLInput.normalizeDomain(once), "")
    }

    let urlMatrix: [(raw: String, expectValid: Bool)] = [
      ("https://example.com/", true),
      ("https://example.com./", true),
      ("http://[::1]:5173/", true),
      ("http://[fe80::1%25en0]/", true),
      ("https://日本語.jp/a", true),
      ("https://./", false),
      ("https://../", false),
      ("https://a..b.com/", false),
      ("http://example.com:0/", false),
      ("mailto:user@example.com", false),
    ]
    for (raw, expectValid) in urlMatrix {
      let url = URL(string: raw)
      let valid = BrowserURLInput.isValidHTTPNavigationURL(url)
      let host = BrowserURLInput.normalizedHost(for: url)
      XCTAssertEqual(valid, expectValid, "isValidHTTPNavigationURL: \(raw)")
      XCTAssertEqual(host != nil, valid, "isValidHTTPNavigationURL と normalizedHost の一致: \(raw)")
    }
  }

  func testRouterMatrixForTerminalAndBrowserSources() {
    let normal = URL(string: "https://docs.orbe.dev/guide")!
    let external = URL(string: "https://WWW.Netflix.COM:8443/watch/1")!
    let subdomain = URL(string: "https://help.netflix.com/")!
    let mailto = URL(string: "mailto:a@example.com")!
    let registered: Set<String> = ["www.netflix.com"]

    // 非 HTTP(S) は常に nil。
    XCTAssertNil(
      BrowserURLRouter.route(
        url: mailto, source: .terminal(forceExternal: false), externalHosts: registered))
    XCTAssertNil(
      BrowserURLRouter.route(
        url: mailto, source: .terminal(forceExternal: true), externalHosts: registered))
    XCTAssertNil(
      BrowserURLRouter.route(url: mailto, source: .browser, externalHosts: registered))

    // 端末: forceExternal == true は登録状態に関わらず externalDirect。
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: normal, source: .terminal(forceExternal: true), externalHosts: []),
      .externalDirect(normal, host: "docs.orbe.dev"))
    // 端末: 未登録は inApp、登録済み（ポート違い含む）は externalDirect、別サブドメインは inApp。
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: normal, source: .terminal(forceExternal: false), externalHosts: registered),
      .inApp(normal))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: external, source: .terminal(forceExternal: false), externalHosts: registered),
      .externalDirect(external, host: "www.netflix.com"))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: subdomain, source: .terminal(forceExternal: false), externalHosts: registered),
      .inApp(subdomain))

    // ブラウザ: 未登録は inApp、登録済みは externalWithCard、バイパス中は inApp。
    XCTAssertEqual(
      BrowserURLRouter.route(url: normal, source: .browser, externalHosts: registered),
      .inApp(normal))
    XCTAssertEqual(
      BrowserURLRouter.route(url: external, source: .browser, externalHosts: registered),
      .externalWithCard(external, host: "www.netflix.com"))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: external, source: .browser, externalHosts: registered,
        bypassedHosts: ["www.netflix.com"]),
      .inApp(external))
    XCTAssertEqual(
      BrowserURLRouter.route(url: subdomain, source: .browser, externalHosts: registered),
      .inApp(subdomain))
  }
}
