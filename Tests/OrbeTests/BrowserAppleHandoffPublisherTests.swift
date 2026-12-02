import Foundation
import XCTest

@testable import Orbe

/// Apple Handoff 公開ポリシー（`BrowserAppleHandoffActivityPolicy`）と
/// 本番窓口（`SystemBrowserAppleHandoffPublisher`）の隔離・差分更新・取り下げ契約を守る。
///
/// 壊れると何が起きるか。ローカル開発 URL や資格情報付き URL・ローカル HTML が他 Apple デバイスへ
/// 漏れる、テストや隔離起動から実機 iPhone へ Handoff 広告が飛ぶ、または URL 変更・閉鎖後も
/// 古いページのアクティビティが OS 側へ残留する。
final class BrowserAppleHandoffPublisherTests: OrbeTestCase {
  func testPolicyEnforcesVisibilityLocalHTMLAndTitleSanitization() {
    let publicURL = URL(string: "https://docs.orbe.dev/guide?x=1")!
    let page = BrowserAppleHandoffPageContext(
      url: publicURL, isLocalHTML: false, title: "  Orbe\u{202E}\nGuide  ")

    // 全条件成立で公開ペイロードを返す（Bidi/改行無害化・空白トリム済み）。
    XCTAssertEqual(
      BrowserAppleHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: page),
      BrowserAppleHandoffActivityPayload(url: publicURL, title: "Orbe Guide"))

    // 空白のみ・制御文字のみのタイトルは nil。
    for emptyTitle in ["   ", "\u{202E}\u{0007}\n\t"] {
      XCTAssertEqual(
        BrowserAppleHandoffActivityPolicy.resolve(
          isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
          pageContext: BrowserAppleHandoffPageContext(
            url: publicURL, isLocalHTML: false, title: emptyTitle)),
        BrowserAppleHandoffActivityPayload(url: publicURL, title: nil))
    }

    // 窓非前面・オーバーレイ・ブラウザ閉鎖・めくり・ローカル HTML・未確定 nil はすべて非公開。
    XCTAssertNil(
      BrowserAppleHandoffActivityPolicy.resolve(
        isWindowKey: false, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: page))
    XCTAssertNil(
      BrowserAppleHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: true, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: page))
    XCTAssertNil(
      BrowserAppleHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: false, isBrowserPeeking: false,
        pageContext: page))
    XCTAssertNil(
      BrowserAppleHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: true,
        pageContext: page))
    XCTAssertNil(
      BrowserAppleHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: BrowserAppleHandoffPageContext(
          url: publicURL, isLocalHTML: true, title: "Local")))
    XCTAssertNil(
      BrowserAppleHandoffActivityPolicy.resolve(
        isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
        pageContext: nil))
  }

  private static let blockedAppleHandoffURLs = [
    "file:///tmp/index.html",
    "about:blank",
    "ftp://docs.orbe.dev/",
    "http://docs.orbe.dev:0/",
    "https://user:pass@docs.orbe.dev/",
    "https://user@docs.orbe.dev/",
    "https://caf%E9@docs.orbe.dev/",
    "https://:caf%E9@docs.orbe.dev/",
    "https://:pass@docs.orbe.dev/",
    "https://@docs.orbe.dev/",
    "http://localhost:5173/",
    "http://LOCALHOST./",
    "http://api.localhost:3000/",
    "http://api.localhost./",
    "http://.local/",
    "http://local/",
    "http://.local:8080/",
    "http://macbook.local:8080/",
    "http://macbook.local./",
    "http://127.0.0.1:8080/",
    "http://127.42.0.1/",
    "http://0.0.0.0:3000/",
    "http://0.1.2.3/",
    "http://169.254.169.254/",
    "http://[::1]:5173/",
    "http://[::1%25lo0]/",
    "http://[fe80::1]/",
    "http://[fe80::1%25en0]/",
    "http://[febf::1]/",
    "http://[2001:db8::1%25en0]/",
    "http://[::]:8080/",
    "http://[::ffff:127.0.0.1]:8080/",
    "http://[::ffff:7f00:1]:8080/",
    "http://[::ffff:0.0.0.0]:8080/",
    "http://[::ffff:0.42.0.1]:8080/",
    "http://[::ffff:169.254.1.2]:8080/",
    "http://[::ffff:0:0]:8080/",
  ]

  func testPolicyExcludesCredentialsAndLocalOnlyHostsWhileAllowingPublicHosts() {
    for blocked in Self.blockedAppleHandoffURLs {
      let url = URL(string: blocked)!
      XCTAssertNil(
        BrowserAppleHandoffActivityPolicy.resolve(
          isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
          pageContext: BrowserAppleHandoffPageContext(url: url, isLocalHTML: false, title: "X")),
        "\(blocked) は Apple Handoff へ公開しない")
    }

    for allowed in [
      "https://docs.orbe.dev/",
      "https://notlocalhost.com/",
      "https://example.local.com/",
      "http://126.255.255.255/",
      "http://128.0.0.0/",
      "http://192.168.1.20:3000/",
      "http://[2001:db8::1]/",
      "http://[::ffff:192.168.1.1]/",
    ] {
      let url = URL(string: allowed)!
      XCTAssertNotNil(
        BrowserAppleHandoffActivityPolicy.resolve(
          isWindowKey: true, hasOverlay: false, isBrowserOpen: true, isBrowserPeeking: false,
          pageContext: BrowserAppleHandoffPageContext(url: url, isLocalHTML: false, title: "OK")),
        "\(allowed) は Apple Handoff 対象")
    }
  }

  /// 既定引数（`isIsolated` 省略）の `SystemBrowserAppleHandoffPublisher` は `StateDir.isIsolated` に従い、
  /// 隔離環境（テスト）では OS へ一切公開しない。
  @MainActor
  func testSystemPublisherDefaultsToStateDirIsolation() {
    XCTAssertTrue(StateDir.isIsolated, "前提: テスト環境は隔離起動")
    var activatedCount = 0
    let publisher = SystemBrowserAppleHandoffPublisher(activate: { _ in activatedCount += 1 })
    publisher.update(
      BrowserAppleHandoffActivityPayload(
        url: URL(string: "https://docs.orbe.dev/isolated")!, title: "Isolated"))
    XCTAssertNil(publisher.currentActivity)
    XCTAssertNil(publisher.currentPayload)
    XCTAssertEqual(activatedCount, 0)
  }

  @MainActor
  func testSystemPublisherIsolationDedupeTitleUpdateAndURLReplacement() {
    let urlA = URL(string: "https://docs.orbe.dev/a")!
    let urlB = URL(string: "https://docs.orbe.dev/b")!

    // 1. 隔離起動ガード: isIsolated == true では公開せず、稼働中の反転時も即座に取り下げる。
    var isolated = true
    var activated: [NSUserActivity] = []
    let publisher = SystemBrowserAppleHandoffPublisher(
      isIsolated: { isolated },
      activate: { activated.append($0) })
    publisher.update(BrowserAppleHandoffActivityPayload(url: urlA, title: "A"))
    XCTAssertNil(publisher.currentActivity)
    XCTAssertTrue(activated.isEmpty)

    // 2. 非隔離時の状態機械（初回作成 → 同値無操作 → タイトル更新・消去 → URL 変更で差し替え）。
    isolated = false
    publisher.update(BrowserAppleHandoffActivityPayload(url: urlA, title: nil))
    let first = publisher.currentActivity
    XCTAssertNotNil(first)
    XCTAssertEqual(first?.activityType, NSUserActivityTypeBrowsingWeb)
    XCTAssertEqual(first?.webpageURL, urlA)
    XCTAssertNil(first?.title)
    XCTAssertEqual(first?.isEligibleForHandoff, true)
    XCTAssertEqual(first?.isEligibleForSearch, false)
    XCTAssertEqual(first?.isEligibleForPublicIndexing, false)
    XCTAssertEqual(activated.count, 1)

    publisher.update(BrowserAppleHandoffActivityPayload(url: urlA, title: nil))
    XCTAssertEqual(activated.count, 1, "同値更新は無操作")

    first?.needsSave = false
    publisher.update(BrowserAppleHandoffActivityPayload(url: urlA, title: "Page A"))
    XCTAssertTrue(publisher.currentActivity === first)
    XCTAssertEqual(first?.title, "Page A")
    XCTAssertEqual(first?.needsSave, true, "同一 URL タイトル更新時は needsSave を立てる")
    XCTAssertEqual(activated.count, 1)

    publisher.update(BrowserAppleHandoffActivityPayload(url: urlA, title: nil))
    XCTAssertTrue(publisher.currentActivity === first)
    XCTAssertNil(first?.title)
    XCTAssertEqual(activated.count, 1)

    publisher.update(BrowserAppleHandoffActivityPayload(url: urlB, title: "Page B"))
    let second = publisher.currentActivity
    XCTAssertNotNil(second)
    XCTAssertFalse(second === first)
    XCTAssertEqual(second?.webpageURL, urlB)
    XCTAssertEqual(second?.title, "Page B")
    XCTAssertEqual(activated.count, 2)

    // 3. nil・再公開・直接 invalidate・稼働中の隔離反転すべてで正しく取り下げ／再作成される。
    publisher.update(nil)
    XCTAssertNil(publisher.currentActivity)
    XCTAssertNil(publisher.currentPayload)

    publisher.update(BrowserAppleHandoffActivityPayload(url: urlB, title: "Page B"))
    XCTAssertFalse(publisher.currentActivity === second, "取り下げ後の同 URL 再公開は新規 activity を起こす")
    XCTAssertEqual(activated.count, 3)

    publisher.invalidate()
    XCTAssertNil(publisher.currentActivity)
    publisher.update(BrowserAppleHandoffActivityPayload(url: urlA, title: "Again"))
    XCTAssertEqual(activated.count, 4)
    isolated = true
    publisher.update(BrowserAppleHandoffActivityPayload(url: urlA, title: "Blocked"))
    XCTAssertNil(publisher.currentActivity, "隔離状態へ転じたら既存 activity も取り下げる")
    XCTAssertEqual(activated.count, 4)
  }
}
