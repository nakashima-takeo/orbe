import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// サイトデータ消去のドメイン照合（ポート除去・IPv6 非括弧・単一末尾ドット除去・
/// 単ラベル完全一致限定・ドメイン Cookie と host-only Cookie の分離）と、
/// プロファイル限定の WebKit データストア消去契約を守る。
///
/// 壊れると何が起きるか。ポート付きローカル開発サーバーや `.example.com` 親ドメイン Cookie が
/// 消去されず完了トーストと実態が食い違う、兄弟サブドメイン・子ドメイン専用・親ホスト専用 Cookie や
/// 単ラベルホストと同名 TLD 配下（`dev` 対 `orbe.dev`）のデータまで巻き込まれて消える、
/// あるいは他プロファイルのログインセッションが消える。
@MainActor
final class BrowserSiteDataTests: OrbeTestCase {
  /// ポート除去・IPv6 非括弧・先頭ドット拒否/単一末尾ドット除去、レコード親方向一致、Cookie 親→子一致を守る。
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
    XCTAssertNil(BrowserSiteDataMatcher.targetHost(for: URL(string: "https://example.com%20/")))
    XCTAssertNil(BrowserSiteDataMatcher.targetHost(for: nil))

    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("Example.COM."), "example.com")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("[::1]"), "::1")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain(" ..Example.COM. "), "")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain(".example.com"), "")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("example.com.."), "")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("..."), "")
    XCTAssertEqual(BrowserSiteDataMatcher.normalizeDomain("[]"), "")

    // WebKit データレコード: 完全一致または複数ラベル親ドメインへの境界一致のみ許可し、子方向・非境界 suffix を拒否する。
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(
        ["example.com"], targetHost: "app.example.com"),
      ["example.com"])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(
        ["sub.example.com"], targetHost: "example.com"),
      [])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(["[::1]"], targetHost: "::1"),
      ["[::1]"])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(
        ["example.com"], targetHost: "notexample.com"),
      [])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(
        ["evil-example.com"], targetHost: "example.com"),
      [])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames([""], targetHost: "example.com"),
      [])

    // Cookie: 先頭ドット付きドメイン Cookie は親→子境界一致、子→親・兄弟・非境界は拒否する。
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

  /// マルチレベル Public Suffix（`github.io` 等）配下で子方向巻き込みを拒否し、
  /// 完全一致優先・次点で最長の複数ラベル親一致のみを選ぶことを守る。
  func testSiteDataMatcherSelectsExactOrLongestParentWithoutChildSweep() {
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(
        ["alice.github.io"], targetHost: "github.io"),
      [], "親ホスト消去で独立子サイトレコードを巻き込まない")
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(
        ["alice.github.io", "bob.github.io"], targetHost: "github.io"),
      [], "完全一致が無い親ホスト消去で子サイトレコードへフォールバックしない")

    let records = ["github.io", "alice.github.io", "bob.github.io"]
    let reversedRecords = Array(records.reversed())
    for list in [records, reversedRecords] {
      XCTAssertEqual(
        BrowserSiteDataMatcher.matchingRecordDisplayNames(list, targetHost: "alice.github.io"),
        ["alice.github.io"], "完全一致が存在するとき親レコードを巻き込まない")
      XCTAssertEqual(
        BrowserSiteDataMatcher.matchingRecordDisplayNames(list, targetHost: "sub.alice.github.io"),
        ["alice.github.io"], "完全一致が無いサブドメインは最長の親一致のみを選ぶ")
      XCTAssertEqual(
        BrowserSiteDataMatcher.matchingRecordDisplayNames(list, targetHost: "github.io"),
        ["github.io"], "親ホスト自身の完全一致のみを選び子サイトを巻き込まない")
    }

    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(
        ["github.io", "alice.github.io", "ALICE.github.io."], targetHost: "sub.alice.github.io"),
      ["alice.github.io", "ALICE.github.io."], "同一最長親名のレコードはすべて対象に含める")
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(["dev"], targetHost: "orbe.dev"),
      [], "単ラベルレコードは親一致の対象外")
  }

  /// 単ラベルホスト（`dev` 等）の双方向非一致と、先頭ドットなし host-only Cookie・IPv6 境界を守る。
  func testSiteDataMatcherIsolatesSingleLabelAndHostOnlyCookies() {
    // 単ラベルホストはレコード・Cookie とも完全一致のみ許可し、同名 TLD 配下とは双方向で非一致。
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(["dev"], targetHost: "dev"), ["dev"])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(["dev"], targetHost: "orbe.dev"), [])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(["orbe.dev"], targetHost: "dev"), [])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(["localhost"], targetHost: "localhost"),
      ["localhost"])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(["localhost"], targetHost: "app.localhost"),
      [])
    XCTAssertEqual(
      BrowserSiteDataMatcher.matchingRecordDisplayNames(["app.localhost"], targetHost: "localhost"),
      [])

    XCTAssertTrue(BrowserSiteDataMatcher.matchesCookieDomain("dev", targetHost: "dev"))
    XCTAssertTrue(BrowserSiteDataMatcher.matchesCookieDomain(".dev", targetHost: "dev"))
    XCTAssertFalse(BrowserSiteDataMatcher.matchesCookieDomain(".dev", targetHost: "orbe.dev"))
    XCTAssertFalse(BrowserSiteDataMatcher.matchesCookieDomain("dev", targetHost: "orbe.dev"))
    XCTAssertFalse(BrowserSiteDataMatcher.matchesCookieDomain(".orbe.dev", targetHost: "dev"))
    XCTAssertFalse(BrowserSiteDataMatcher.matchesCookieDomain("orbe.dev", targetHost: "dev"))

    // host-only Cookie は完全一致のみ対象とし、サブドメイン消去で親ホスト専用 Cookie を巻き込まない。
    XCTAssertTrue(
      BrowserSiteDataMatcher.matchesCookieDomain("example.com", targetHost: "example.com"))
    XCTAssertFalse(
      BrowserSiteDataMatcher.matchesCookieDomain("example.com", targetHost: "app.example.com"),
      "親ホスト専用の host-only Cookie はサブドメイン消去で消さない")
    XCTAssertFalse(
      BrowserSiteDataMatcher.matchesCookieDomain("..example.com", targetHost: "app.example.com"))
    XCTAssertTrue(BrowserSiteDataMatcher.matchesCookieDomain("::1", targetHost: "::1"))
    XCTAssertFalse(BrowserSiteDataMatcher.matchesCookieDomain(".::1", targetHost: "::1"))
    XCTAssertFalse(BrowserSiteDataMatcher.matchesCookieDomain(".[::1]", targetHost: "::1"))
  }

  /// 本物の非永続 `WKWebsiteDataStore` 上で、サブドメイン消去時に兄弟サブドメイン・親 host-only・
  /// 無関係ホスト・別プロファイルの Cookie をすべて残し、対象と親ドメイン Cookie のみ消去する。
  func testClearSiteDataTargetsOnlyMatchingCookiesInSpecifiedProfile() throws {
    let registry = BrowserDataStoreRegistry()
    let profileA = UUID()
    let profileB = UUID()
    let storeA = registry.store(for: profileA)
    let storeB = registry.store(for: profileB)

    try setCookie(name: "host", domain: "app.example.com", in: storeA)
    try setCookie(name: "parentDomain", domain: ".example.com", in: storeA)
    try setCookie(name: "parentHostOnly", domain: "example.com", in: storeA)
    try setCookie(name: "siblingHost", domain: "sibling.example.com", in: storeA)
    try setCookie(name: "siblingDomain", domain: ".sibling.example.com", in: storeA)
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
      remainingA, ["parentHostOnly", "siblingHost", "siblingDomain", "other", "otherOrg"],
      "対象ホストと親ドメイン Cookie のみ消去し、親 host-only・兄弟サブドメイン・無関係ホストは残す")
    XCTAssertEqual(
      remainingB, ["otherProfile", "otherProfileHost"],
      "別プロファイルの同一ホスト・親ドメイン Cookie は一切消さない")
  }

  /// 本物の非永続 `WKWebsiteDataStore` 上で、親ホスト消去時の子ドメイン専用 Cookie 残存と、
  /// 単ラベルホスト（`dev`）と公開 TLD 配下（`orbe.dev`）の双方向非干渉を守る。
  func testClearSiteDataPreservesChildSubdomainAndSingleLabelIsolation() throws {
    let registry = BrowserDataStoreRegistry()

    // 親ホスト消去で親の host-only・ドメイン Cookie を消しつつ、子ドメイン専用 Cookie は残す。
    let parentProfile = UUID()
    let parentStore = registry.store(for: parentProfile)
    try setCookie(name: "parentHostOnly", domain: "example.com", in: parentStore)
    try setCookie(name: "parentDomain", domain: ".example.com", in: parentStore)
    try setCookie(name: "childHost", domain: "child.example.com", in: parentStore)
    try setCookie(name: "childDomain", domain: ".child.example.com", in: parentStore)

    var parentDone = false
    registry.clearSiteData(for: parentProfile, targetHost: "example.com") { parentDone = $0 }
    pumpMain(until: { parentDone }, timeout: 5, "親ホスト消去が完了する")
    XCTAssertEqual(
      Set(fetchCookies(in: parentStore).map(\.name)), ["childHost", "childDomain"],
      "親ホスト消去時に子サブドメイン専用の Cookie まで巻き込まない")

    // 単ラベルホスト（dev）と複数ラベルドメイン（orbe.dev）は双方向で巻き込まない。
    let singleLabelProfile = UUID()
    let singleStore = registry.store(for: singleLabelProfile)
    for (name, domain) in [
      ("devHost", "dev"), ("devDot", ".dev"),
      ("orbeDevHost", "orbe.dev"), ("orbeDevDot", ".orbe.dev"),
    ] {
      try setCookie(name: name, domain: domain, in: singleStore)
    }

    var orbeDone = false
    registry.clearSiteData(for: singleLabelProfile, targetHost: "orbe.dev") { orbeDone = $0 }
    pumpMain(until: { orbeDone }, timeout: 5, "orbe.dev 消去が完了する")
    XCTAssertEqual(
      Set(fetchCookies(in: singleStore).map(\.name)), ["devHost", "devDot"],
      "公開ドメイン消去で同名 TLD の単ラベルホスト Cookie を巻き込まない")

    let reverseProfile = UUID()
    let reverseStore = registry.store(for: reverseProfile)
    for (name, domain) in [
      ("devHost", "dev"), ("devDot", ".dev"),
      ("orbeDevHost", "orbe.dev"), ("orbeDevDot", ".orbe.dev"),
    ] {
      try setCookie(name: name, domain: domain, in: reverseStore)
    }

    var devDone = false
    registry.clearSiteData(for: reverseProfile, targetHost: "dev") { devDone = $0 }
    pumpMain(until: { devDone }, timeout: 5, "単ラベル dev 消去が完了する")
    XCTAssertEqual(
      Set(fetchCookies(in: reverseStore).map(\.name)), ["orbeDevHost", "orbeDevDot"],
      "単ラベルホスト消去で同名 TLD 配下の別サイト Cookie を巻き込まない")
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
