import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// サイトデータ消去のドメイン照合（ポート除去・IPv6 非括弧・先頭ドット正規化・親/子境界）と、
/// プロファイル限定の WebKit データストア消去契約を守る。
///
/// 壊れると何が起きるか。ポート付きローカル開発サーバーや `.example.com` 親ドメイン Cookie が
/// 消去されず完了トーストと実態が食い違う、部分一致で無関係なドメイン（`notexample.com`）まで消える、
/// あるいは他プロファイルのログインセッションが巻き込まれて消える。
@MainActor
final class BrowserSiteDataTests: OrbeTestCase {
  /// ポート除去・IPv6 非括弧・先頭/末尾ドット除去、レコード双方向一致、Cookie 親→子片方向一致を守る。
  func testSiteDataMatcherNormalizesDomainsAndEnforcesBoundarySemantics() {
    XCTAssertEqual(
      BrowserSiteDataMatcher.targetHost(for: URL(string: "http://LOCALHOST:5173/app")), "localhost")
    XCTAssertEqual(
      BrowserSiteDataMatcher.targetHost(for: URL(string: "https://[::1]:8443/")), "::1")
    XCTAssertEqual(
      BrowserSiteDataMatcher.targetHost(for: URL(string: "https://App.Example.COM./a")),
      "app.example.com")
    XCTAssertNil(BrowserSiteDataMatcher.targetHost(for: URL(string: "file:///tmp/a")))
    XCTAssertNil(BrowserSiteDataMatcher.targetHost(for: URL(string: "https://./")))
    XCTAssertNil(BrowserSiteDataMatcher.targetHost(for: nil))

    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("Example.COM."), "example.com")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("[::1]"), "::1")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain(" ..Example.COM. "), "")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain(".example.com"), "")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("example.com.."), "")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("..."), "")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("[]"), "")

    // WebKit データレコード: 双方向ドット境界一致のみ許可し、非境界 suffix を拒否する。
    XCTAssertTrue(
      BrowserSiteDataMatcher.matchesRecordDisplayName("example.com", targetHost: "app.example.com"))
    XCTAssertTrue(
      BrowserSiteDataMatcher.matchesRecordDisplayName("sub.example.com", targetHost: "example.com"))
    XCTAssertTrue(BrowserSiteDataMatcher.matchesRecordDisplayName("[::1]", targetHost: "::1"))
    XCTAssertFalse(
      BrowserSiteDataMatcher.matchesRecordDisplayName("example.com", targetHost: "notexample.com"))
    XCTAssertFalse(
      BrowserSiteDataMatcher.matchesRecordDisplayName(
        "evil-example.com", targetHost: "example.com"))
    XCTAssertFalse(BrowserSiteDataMatcher.matchesRecordDisplayName("", targetHost: "example.com"))

    // Cookie: 先頭ドット除去＋完全一致または親ドメイン→子ホストの片方向一致のみ許可する。
    XCTAssertTrue(
      BrowserSiteDataMatcher.matchesCookieDomain(".example.com", targetHost: "app.example.com"))
    XCTAssertTrue(
      BrowserSiteDataMatcher.matchesCookieDomain(".example.com", targetHost: "example.com"))
    XCTAssertFalse(
      BrowserSiteDataMatcher.matchesCookieDomain("app.example.com", targetHost: "example.com"),
      "親ホスト消去で子ドメイン専用 Cookie は消さない")
    XCTAssertFalse(
      BrowserSiteDataMatcher.matchesCookieDomain("a.example.com", targetHost: "b.example.com"))
    XCTAssertFalse(
      BrowserSiteDataMatcher.matchesCookieDomain(".example.com", targetHost: "badexample.com"))
  }

  /// 本物の非永続 `WKWebsiteDataStore` 上で、対象プロファイルの該当ホストと親ドメイン Cookie のみ削除し、
  /// 同プロファイルの無関係ホストおよび別プロファイルの同一ホスト Cookie を無傷で保つ。
  func testClearSiteDataTargetsOnlyMatchingCookiesInSpecifiedProfile() throws {
    let registry = BrowserDataStoreRegistry()
    let profileA = UUID()
    let profileB = UUID()
    let storeA = registry.store(for: profileA)
    let storeB = registry.store(for: profileB)

    try setCookie(name: "host", domain: "app.example.com", in: storeA)
    try setCookie(name: "parent", domain: ".example.com", in: storeA)
    try setCookie(name: "other", domain: "notexample.com", in: storeA)
    try setCookie(name: "otherOrg", domain: "other.org", in: storeA)
    try setCookie(name: "otherProfile", domain: ".example.com", in: storeB)
    try setCookie(name: "otherProfileHost", domain: "app.example.com", in: storeB)

    // 空ホストは同期的に false を返し何もしない。
    var emptyResult: Bool?
    registry.clearSiteData(for: profileA, targetHost: "   ") { emptyResult = $0 }
    XCTAssertEqual(emptyResult, false)

    var completed: Bool?
    registry.clearSiteData(for: profileA, targetHost: "app.example.com") { completed = $0 }
    pumpMain(until: { completed != nil }, timeout: 5, "サイトデータ消去が完了する")
    XCTAssertEqual(completed, true)

    let remainingA = Set(fetchCookies(in: storeA).map(\.name))
    let remainingB = Set(fetchCookies(in: storeB).map(\.name))
    XCTAssertEqual(
      remainingA, ["other", "otherOrg"],
      "対象ホストと親ドメイン Cookie を消去し、無関係ホストは残す")
    XCTAssertEqual(
      remainingB, ["otherProfile", "otherProfileHost"],
      "別プロファイルの同一ホスト・親ドメイン Cookie は一切消さない")
  }

  private func setCookie(name: String, domain: String, in store: WKWebsiteDataStore) throws {
    let cookie = try XCTUnwrap(
      HTTPCookie(properties: [
        .name: name,
        .value: "1",
        .domain: domain,
        .path: "/",
      ]))
    var done = false
    store.httpCookieStore.setCookie(cookie) { done = true }
    pumpMain(until: { done }, timeout: 5, "Cookie \(name) を投入する")
  }

  private func fetchCookies(in store: WKWebsiteDataStore) -> [HTTPCookie] {
    var fetched: [HTTPCookie]?
    store.httpCookieStore.getAllCookies { fetched = $0 }
    pumpMain(until: { fetched != nil }, timeout: 5, "Cookie 一覧を取得する")
    return fetched ?? []
  }
}
