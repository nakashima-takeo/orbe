import Foundation
import XCTest

@testable import Orbe

/// `BrowserURLInput` のポート無しドメイン正規化（冪等性・不正入力拒否）と
/// 共通 `BrowserURLRouter` の振り分け規則を守る。
///
/// 壊れると何が起きるか。正規化の非冪等性で DB 起動時にブラウザ構成全体が破損退避される、
/// ポート違い・大文字・IPv6 ホストで外部自動転送が機能しない、別サブドメインが誤転送される、
/// または端末リンクがブラウザのタブ一時バイパスに巻き込まれて外部へ渡らなくなる。
final class BrowserURLRouterTests: OrbeTestCase {
  private static let validDomainCases: [(raw: String, expected: String)] = [
    ("Example.COM.", "example.com"),
    ("sub.example.com.", "sub.example.com"),
    ("[::1]", "::1"),
    ("::1", "::1"),
    ("[2001:DB8::1]", "2001:db8::1"),
    ("[::ffff:127.0.0.1]", "::ffff:127.0.0.1"),
    ("[fe80::1%en0]", "fe80::1%en0"),
    ("fe80::1%en0", "fe80::1%en0"),
    ("127.0.0.1", "127.0.0.1"),
    ("localhost", "localhost"),
    ("日本語.jp", "xn--wgv71a119e.jp"),
    ("München.de", "xn--mnchen-3ya.de"),
    ("my_service.local", "my_service.local"),
  ]

  private static let invalidDomainCases = [
    "", "   ", ".", "..", "...",
    "  Example.COM.  ", " example.com", "example.com ", ".example.com", "example.com..",
    "..sub.example.com..",
    "[[::1]]", ".[::1].", ".::1", "::1.",
    "[ example.com ]", "[   ]", "[]", "[::1]:8080", "[ ::1 ]", "[example.com]",
    "[::1%en0.]", "::1%en 0", "::1%en/0", "::1%", "::1%%en0", "::1\0abc",
    "example.com:8080", "127.0.0.1:8080", "https://example.com", "http://[::1]",
    "a b", "a\nb", "a\tb", "a\u{3000}b",
    "a/b", "a?b", "a#b", "user@example.com", "a\\b", "a..b.com",
    "ex\u{202E}ample.com", "ex\u{200B}ample.com", "[\u{0301}::1]",
  ]

  /// `normalizeDomain` は常に冪等で不正ホストを空文字で拒否し、
  /// `isValidHTTPNavigationURL`・`normalizedHost`・`BrowserSiteDataMatcher.targetHost` が単一規則を共有する。
  func testNormalizeDomainIdempotencyAndStrictHostValidation() {
    for (raw, expected) in Self.validDomainCases {
      let once = BrowserURLInput.normalizeDomain(raw)
      XCTAssertEqual(once, expected, "入力: \(raw)")
      XCTAssertEqual(
        BrowserURLInput.normalizeDomain(once), once, "normalizeDomain は冪等であること: \(raw)")
    }
    for raw in Self.invalidDomainCases {
      let once = BrowserURLInput.normalizeDomain(raw)
      XCTAssertEqual(once, "", "不正ホストは空文字で拒否する: \(String(reflecting: raw))")
      XCTAssertEqual(BrowserURLInput.normalizeDomain(once), "")
    }

    let urlMatrix: [(raw: String, host: String?)] = [
      ("https://Docs.Orbe.dev:8443/guide?a=1", "docs.orbe.dev"),
      ("https://example.com./", "example.com"),
      ("http://[::1]:5173/", "::1"),
      ("http://[fe80::1%25en0]/", "fe80::1%en0"),
      ("https://日本語.jp/a", "xn--wgv71a119e.jp"),
      ("https://./", nil),
      ("https://../", nil),
      ("https://a..b.com/", nil),
      ("http://example.com:0/", nil),
      ("mailto:user@example.com", nil),
      ("file:///tmp/index.html", nil),
      ("javascript:alert(1)", nil),
    ]
    for (raw, expectedHost) in urlMatrix {
      let url = URL(string: raw)
      let host = BrowserURLInput.normalizedHost(for: url)
      XCTAssertEqual(host, expectedHost, "normalizedHost: \(raw)")
      XCTAssertEqual(
        BrowserURLInput.isValidHTTPNavigationURL(url), expectedHost != nil,
        "isValidHTTPNavigationURL と normalizedHost の一致: \(raw)")
    }
    XCTAssertEqual(
      BrowserSiteDataMatcher.targetHost(for: URL(string: "https://WWW.Netflix.COM:443/browse")),
      "www.netflix.com")
  }

  /// 端末クリック・ブラウザ遷移の双方で、非 HTTP(S) 除外・強制外部・登録ホスト完全一致・
  /// IPv6・サブドメイン非一致・ブラウザ専用バイパス規則が一貫して働く。
  func testRouterMatrixForTerminalAndBrowserSources() {
    let normal = URL(string: "https://docs.orbe.dev/guide")!
    let external = URL(string: "https://WWW.Netflix.COM:8443/watch/1")!
    let subdomain = URL(string: "https://help.netflix.com/")!
    let ipv6 = URL(string: "http://[::1]:5173/app")!
    let registered: Set<String> = ["www.netflix.com", "::1"]

    // 非 HTTP(S) および不正ホスト HTTP(S) は常に nil。
    for invalid in [URL(string: "mailto:a@example.com")!, URL(string: "https://./")!] {
      XCTAssertNil(
        BrowserURLRouter.route(
          url: invalid, source: .terminal(forceExternal: false), externalHosts: registered))
      XCTAssertNil(
        BrowserURLRouter.route(
          url: invalid, source: .terminal(forceExternal: true), externalHosts: registered))
      XCTAssertNil(
        BrowserURLRouter.route(url: invalid, source: .browser, externalHosts: registered))
    }

    // 端末: forceExternal は登録有無を問わず externalDirect、通常時は登録済み（IPv6 含む）のみ externalDirect。
    // ブラウザの一時バイパス集合は端末経路へ影響しない。
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: normal, source: .terminal(forceExternal: true), externalHosts: []),
      .externalDirect(normal, host: "docs.orbe.dev"))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: external, source: .terminal(forceExternal: true), externalHosts: registered),
      .externalDirect(external, host: "www.netflix.com"))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: normal, source: .terminal(forceExternal: false), externalHosts: registered),
      .inApp(normal))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: external, source: .terminal(forceExternal: false), externalHosts: registered,
        bypassedHosts: ["www.netflix.com"]),
      .externalDirect(external, host: "www.netflix.com"))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: ipv6, source: .terminal(forceExternal: false), externalHosts: registered),
      .externalDirect(ipv6, host: "::1"))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: subdomain, source: .terminal(forceExternal: false), externalHosts: registered),
      .inApp(subdomain))

    // ブラウザ: 未登録・サブドメイン・バイパス中は inApp、登録済み（IPv6 含む）は externalWithCard。
    XCTAssertEqual(
      BrowserURLRouter.route(url: normal, source: .browser, externalHosts: registered),
      .inApp(normal))
    XCTAssertEqual(
      BrowserURLRouter.route(url: external, source: .browser, externalHosts: registered),
      .externalWithCard(external, host: "www.netflix.com"))
    XCTAssertEqual(
      BrowserURLRouter.route(url: ipv6, source: .browser, externalHosts: registered),
      .externalWithCard(ipv6, host: "::1"))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: external, source: .browser, externalHosts: registered,
        bypassedHosts: ["www.netflix.com"]),
      .inApp(external))
    XCTAssertEqual(
      BrowserURLRouter.route(url: subdomain, source: .browser, externalHosts: registered),
      .inApp(subdomain))
  }

  /// パーセントエンコード済み UTF-8 の UTS #46 ドット・IDN・キリル文字ホモグラフ・偽スラッシュおよび
  /// ローカルホスト判定が単一の IDNA 正規化を通って一致・無害化されることを守る。
  func testPercentEncodedIDNAUTS46DotsHomographAndLocalOnlyHostGuards() throws {
    // 1. UTS #46 全角句点（%E3%80%82）を含む URL が www.netflix.com へ正規化され自動転送ルールに一致する。
    let uts46URL = try XCTUnwrap(URL(string: "https://www%E3%80%82netflix%E3%80%82com/watch"))
    XCTAssertEqual(BrowserURLInput.normalizedHost(for: uts46URL), "www.netflix.com")
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: uts46URL, source: .terminal(forceExternal: false), externalHosts: ["www.netflix.com"]),
      .externalDirect(uts46URL, host: "www.netflix.com"))
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: uts46URL, source: .browser, externalHosts: ["www.netflix.com"]),
      .externalWithCard(uts46URL, host: "www.netflix.com"))

    // 2. パーセントエンコード IDN と Unicode 直接入力が同一 Punycode A-label へ揃い自動転送一致する。
    let encodedIDN = try XCTUnwrap(URL(string: "https://%E6%97%A5%E6%9C%AC%E8%AA%9E.jp/a"))
    let expectedIDN = "xn--wgv71a119e.jp"
    XCTAssertEqual(BrowserURLInput.normalizeDomain("日本語.jp"), expectedIDN)
    XCTAssertEqual(BrowserURLInput.normalizedHost(for: encodedIDN), expectedIDN)
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: encodedIDN, source: .terminal(forceExternal: false), externalHosts: [expectedIDN]),
      .externalDirect(encodedIDN, host: expectedIDN))

    // 3. キリル文字ホモグラフ（pаypal.com）は normalizedHost / display 双方で Punycode A-label へ揃う。
    let homographURL = try XCTUnwrap(URL(string: "https://p%D0%B0ypal.com/login"))
    XCTAssertEqual(BrowserURLInput.normalizedHost(for: homographURL), "xn--pypal-4ve.com")
    XCTAssertEqual(BrowserURLInput.display(homographURL)?.host, "xn--pypal-4ve.com")

    // 4. 偽スラッシュ（U+2215 %E2%88%95）入りホストは Punycode 化されて生 Unicode 偽装表示を許さず、example.com にも誤一致しない。
    let fakeSlashURL = try XCTUnwrap(URL(string: "https://example.com%E2%88%95evil.com/"))
    XCTAssertEqual(
      BrowserURLInput.normalizedHost(for: fakeSlashURL), "example.xn--comevil-ef0d.com")
    XCTAssertEqual(BrowserURLInput.display(fakeSlashURL)?.host, "example.xn--comevil-ef0d.com")
    XCTAssertEqual(
      BrowserURLRouter.route(
        url: fakeSlashURL, source: .terminal(forceExternal: false), externalHosts: ["example.com"]),
      .inApp(fakeSlashURL))

    // 5. UTS #46 ドットを含むローカル専用ホストも正規化後に local-only として除外される。
    let encodedLocal = try XCTUnwrap(URL(string: "http://foo%E3%80%82localhost/x"))
    let normalizedLocal = try XCTUnwrap(BrowserURLInput.normalizedHost(for: encodedLocal))
    XCTAssertEqual(normalizedLocal, "foo.localhost")
    XCTAssertTrue(BrowserAppleHandoffActivityPolicy.isLocalOnlyHost(normalizedLocal))
    XCTAssertTrue(BrowserAppleHandoffActivityPolicy.isLocalOnlyHost("foo\u{3002}localhost"))
  }
}
