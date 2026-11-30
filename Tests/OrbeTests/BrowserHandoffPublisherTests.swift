import Foundation
import XCTest

@testable import Orbe

/// Apple Handoff 公開ポリシー（`BrowserHandoffActivityPolicy`）と
/// 本番窓口（`SystemBrowserHandoffPublisher`）の隔離・差分更新・取り下げ契約を守る。
final class BrowserHandoffPublisherTests: OrbeTestCase {
  func testPolicyEnforcesVisibilityLocalHostCredentialsAndTitleSanitization() {
    let publicURL = URL(string: "https://docs.orbe.dev/guide?x=1")!
    let page = BrowserHandoffPageContext(
      url: publicURL, isLocalHTML: false, title: "  Orbe\u{202E}\nGuide  ")

    // 全条件成立で公開ペイロードを返す（Bidi/改行無害化・空白トリム済み）。
    XCTAssertEqual(
      BrowserHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: page),
      BrowserHandoffActivityPayload(url: publicURL, title: "Orbe Guide"))

    // タイトル空なら nil。
    XCTAssertEqual(
      BrowserHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: BrowserHandoffPageContext(url: publicURL, isLocalHTML: false, title: "   ")),
      BrowserHandoffActivityPayload(url: publicURL, title: nil))

    // 窓非前面・オーバーレイ・ブラウザ閉鎖・めくり・ローカル HTML・未確定 nil はすべて非公開。
    XCTAssertNil(
      BrowserHandoffActivityPolicy.resolve(
        isWindowKey: false, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: page))
    XCTAssertNil(
      BrowserHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: true, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: page))
    XCTAssertNil(
      BrowserHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: false, isBrowserPeeking: false,
        pageContext: page))
    XCTAssertNil(
      BrowserHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: true,
        pageContext: page))
    XCTAssertNil(
      BrowserHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: BrowserHandoffPageContext(url: publicURL, isLocalHTML: true, title: "Local")))
    XCTAssertNil(
      BrowserHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: nil))
  }

  func testPolicyExcludesCredentialsAndLocalOnlyHostsWhileAllowingPublicHosts() {
    for blocked in [
      "https://user:pass@docs.orbe.dev/",
      "https://user@docs.orbe.dev/",
      "https://@docs.orbe.dev/",
      "http://localhost:5173/",
      "http://api.localhost:3000/",
      "http://.local/",
      "http://local/",
      "http://.local:8080/",
      "http://macbook.local:8080/",
      "http://127.0.0.1:8080/",
      "http://127.42.0.1/",
      "http://0.0.0.0:3000/",
      "http://[::1]:5173/",
      "http://[::]:8080/",
      "http://[::ffff:127.0.0.1]:8080/",
      "http://[::ffff:0.0.0.0]:8080/",
    ] {
      let url = URL(string: blocked)!
      XCTAssertNil(
        BrowserHandoffActivityPolicy.resolve(
          isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
          pageContext: BrowserHandoffPageContext(url: url, isLocalHTML: false, title: "X")),
        "\(blocked) は Apple Handoff へ公開しない")
    }

    for allowed in [
      "https://docs.orbe.dev/",
      "http://192.168.1.20:3000/",
      "http://[2001:db8::1]/",
    ] {
      let url = URL(string: allowed)!
      XCTAssertNotNil(
        BrowserHandoffActivityPolicy.resolve(
          isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
          pageContext: BrowserHandoffPageContext(url: url, isLocalHTML: false, title: "OK")),
        "\(allowed) は Apple Handoff 対象")
    }
  }

  @MainActor
  func testSystemPublisherIsolationDedupeTitleUpdateAndURLReplacement() {
    let urlA = URL(string: "https://docs.orbe.dev/a")!
    let urlB = URL(string: "https://docs.orbe.dev/b")!

    // 1. 隔離起動ガード: isIsolated == true のときはアクティビティを一切作らない。
    var isolatedActivations = 0
    let isolatedPublisher = SystemBrowserHandoffPublisher(
      isIsolated: { true },
      activate: { _ in isolatedActivations += 1 })
    isolatedPublisher.update(BrowserHandoffActivityPayload(url: urlA, title: "A"))
    XCTAssertNil(isolatedPublisher.currentActivity)
    XCTAssertEqual(isolatedActivations, 0)

    // 2. 非隔離時の状態機械（初回作成 → 同値無操作 → タイトル更新のみ → URL 変更で差し替え → nil 取り下げ）。
    var activated: [NSUserActivity] = []
    let publisher = SystemBrowserHandoffPublisher(
      isIsolated: { false },
      activate: { activated.append($0) })

    publisher.update(BrowserHandoffActivityPayload(url: urlA, title: nil))
    let first = publisher.currentActivity
    XCTAssertNotNil(first)
    XCTAssertEqual(first?.activityType, NSUserActivityTypeBrowsingWeb)
    XCTAssertEqual(first?.webpageURL, urlA)
    XCTAssertNil(first?.title)
    XCTAssertEqual(first?.isEligibleForHandoff, true)
    XCTAssertEqual(first?.isEligibleForSearch, false)
    XCTAssertEqual(first?.isEligibleForPublicIndexing, false)
    XCTAssertEqual(activated.count, 1)

    // 同値更新は無操作。
    publisher.update(BrowserHandoffActivityPayload(url: urlA, title: nil))
    XCTAssertEqual(activated.count, 1)

    // 同一 URL でタイトル遅延到着 → 既存 activity を維持したまま title 更新。
    publisher.update(BrowserHandoffActivityPayload(url: urlA, title: "Page A"))
    XCTAssertTrue(publisher.currentActivity === first)
    XCTAssertEqual(first?.title, "Page A")
    XCTAssertEqual(activated.count, 1)

    // URL 変化で新規 activity へ差し替え。
    publisher.update(BrowserHandoffActivityPayload(url: urlB, title: "Page B"))
    let second = publisher.currentActivity
    XCTAssertNotNil(second)
    XCTAssertFalse(second === first)
    XCTAssertEqual(second?.webpageURL, urlB)
    XCTAssertEqual(second?.title, "Page B")
    XCTAssertEqual(activated.count, 2)

    // nil で取り下げ。
    publisher.update(nil)
    XCTAssertNil(publisher.currentActivity)
    XCTAssertNil(publisher.currentPayload)
  }
}
