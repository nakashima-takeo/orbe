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
