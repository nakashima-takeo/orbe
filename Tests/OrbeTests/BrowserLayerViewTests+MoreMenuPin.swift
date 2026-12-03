import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `⋯` メニューのピン留め状態解決（`BrowserMoreMenuPopover.resolvePinState`）と `toggleActiveTabPin()` の
/// 整合——URL 未設定の `.pinned` タブの `TODAY` 降格許可、URL 未設定の `.today` / `.favorite` タブの無効化・
/// 区分ラベル維持、および背後ページ付き案内カード中の `.pinned` タブ降格抑止を守る。
extension BrowserLayerViewTests {
  /// `resolvePinState` の全分岐（タブ不在・URL 未設定・通常表示・背後ページ付き案内カード中）が
  /// 仕様どおりのラベルと有効可否を返すことを固定する。
  func testMoreMenuPinStateMatrixWithoutURLAndWithUnderlyingHandoff() {
    let spaceId = UUID()
    let now = Date()
    func makeTab(_ section: BrowserTabSection, url: URL? = nil) -> BrowserTab {
      BrowserTab(
        id: UUID(), spaceId: spaceId, section: section, position: 0, url: url, title: "",
        createdAt: now, lastActiveAt: now)
    }

    let empty = BrowserMoreMenuPopover.resolvePinState(
      activeTab: nil, hasURL: false, hasUnderlyingHandoffPage: false)
    XCTAssertEqual(empty.titleKey, .browserMorePin)
    XCTAssertFalse(empty.isEnabled)

    // URL 未設定: .pinned のみ「ピン留めを外す」有効、.today は「ピン留めする」無効、.favorite はお気に入り済み無効。
    let pinnedNoURL = BrowserMoreMenuPopover.resolvePinState(
      activeTab: makeTab(.pinned), hasURL: false, hasUnderlyingHandoffPage: false)
    XCTAssertEqual(pinnedNoURL.titleKey, .browserMoreUnpin)
    XCTAssertTrue(pinnedNoURL.isEnabled, "URL 未設定でも .pinned は降格を有効にする")

    let todayNoURL = BrowserMoreMenuPopover.resolvePinState(
      activeTab: makeTab(.today), hasURL: false, hasUnderlyingHandoffPage: false)
    XCTAssertEqual(todayNoURL.titleKey, .browserMorePin)
    XCTAssertFalse(todayNoURL.isEnabled, "URL 未設定の .today はピン留め無効")

    let favoriteNoURL = BrowserMoreMenuPopover.resolvePinState(
      activeTab: makeTab(.favorite), hasURL: false, hasUnderlyingHandoffPage: false)
    XCTAssertEqual(favoriteNoURL.titleKey, .browserMoreAlreadyFavorite)
    XCTAssertFalse(favoriteNoURL.isEnabled, "URL 未設定でも .favorite はお気に入り登録済み表示")

    // 背後ページ付き案内カード中: URL 有無を問わず全区分で無効・現在区分ラベルを維持。
    for hasURL in [false, true] {
      let pinnedBlocked = BrowserMoreMenuPopover.resolvePinState(
        activeTab: makeTab(.pinned), hasURL: hasURL, hasUnderlyingHandoffPage: true)
      XCTAssertEqual(pinnedBlocked.titleKey, .browserMoreUnpin)
      XCTAssertFalse(pinnedBlocked.isEnabled)

      let todayBlocked = BrowserMoreMenuPopover.resolvePinState(
        activeTab: makeTab(.today), hasURL: hasURL, hasUnderlyingHandoffPage: true)
      XCTAssertEqual(todayBlocked.titleKey, .browserMorePin)
      XCTAssertFalse(todayBlocked.isEnabled)

      let favoriteBlocked = BrowserMoreMenuPopover.resolvePinState(
        activeTab: makeTab(.favorite), hasURL: hasURL, hasUnderlyingHandoffPage: true)
      XCTAssertEqual(favoriteBlocked.titleKey, .browserMoreAlreadyFavorite)
      XCTAssertFalse(favoriteBlocked.isEnabled)
    }

    // 通常 URL あり: .today / .pinned は有効、.favorite は無効。
    let sampleURL = URL(string: "https://example.com/")!
    let todayWithURL = BrowserMoreMenuPopover.resolvePinState(
      activeTab: makeTab(.today, url: sampleURL), hasURL: true, hasUnderlyingHandoffPage: false)
    XCTAssertEqual(todayWithURL.titleKey, .browserMorePin)
    XCTAssertTrue(todayWithURL.isEnabled)

    let pinnedWithURL = BrowserMoreMenuPopover.resolvePinState(
      activeTab: makeTab(.pinned, url: sampleURL), hasURL: true, hasUnderlyingHandoffPage: false)
    XCTAssertEqual(pinnedWithURL.titleKey, .browserMoreUnpin)
    XCTAssertTrue(pinnedWithURL.isEnabled)
  }

  /// URL 未設定の `.pinned` タブを `⋯` メニュー操作で `.today` へ降格できトーストが出ること、
  /// URL 未設定の `.today` / `.favorite` タブでは無動作かつラベルが描き分けられること、
  /// および背後ページ付き案内カード表示中の `.pinned` タブは引き続き降格不可であることを守る。
  func testMoreMenuUnpinsURLLessPinnedTabAndGuardsTodayFavoriteAndHandoff() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><title>Page</title><p>ok</p>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let browser = hosted.browser
    let free = try XCTUnwrap(browser.session.store.freeSpaces.first)
    XCTAssertTrue(browser.session.selectSpace(.free(free.id)))
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    try assertURLLessMoreMenuPinBehavior(in: hosted, spaceId: free.id)
    try assertUnderlyingHandoffPinnedTabDemotionGuard(
      in: hosted, spaceId: free.id, pageURL: server.url(for: "/page"))
  }

  private func assertURLLessMoreMenuPinBehavior(in hosted: Hosted, spaceId: UUID) throws {
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session

    // 1. 対の確認: URL 未設定 .today タブはピン留め不可（無動作・トーストなし）。
    let todayTab = try XCTUnwrap(
      session.openTab(in: spaceId, section: .today, url: nil, activate: true))
    XCTAssertNil(session.activeHTTPURL)
    let todayShot = try captureMoreMenuSnapshot(browser: browser, window: window)
    browser.toastModel.clear()
    browser.toggleActiveTabPin()
    XCTAssertEqual(session.store.tab(id: todayTab.id)?.section, .today)
    XCTAssertNil(browser.toastModel.message, "URL 未設定の .today ではトーストを出さない")
    browser.closePopover()

    // 2. 対の確認: URL 未設定 .favorite タブは「お気に入りに登録済み」表示・無動作。
    let favoriteTab = try XCTUnwrap(
      session.openTab(in: spaceId, section: .favorite, url: nil, activate: true))
    XCTAssertNil(session.activeHTTPURL)
    let favoriteShot = try captureMoreMenuSnapshot(browser: browser, window: window)
    browser.toastModel.clear()
    browser.toggleActiveTabPin()
    XCTAssertEqual(session.store.tab(id: favoriteTab.id)?.section, .favorite)
    XCTAssertNil(browser.toastModel.message)
    browser.closePopover()

    // 3. URL 未設定 .pinned タブ: 「ピン留めを外す」有効表示・降格とトースト通知・メニュー維持。
    let pinnedTab = try XCTUnwrap(
      session.openTab(in: spaceId, section: .pinned, url: nil, activate: true))
    XCTAssertNil(session.activeHTTPURL)
    let pinnedShot = try captureMoreMenuSnapshot(browser: browser, window: window)
    XCTAssertTrue(
      bitmapDiffers(pinnedShot, todayShot),
      "URL 未設定の .pinned と .today で ⋯ メニューのピン留め行表示が異なる")
    XCTAssertTrue(
      bitmapDiffers(pinnedShot, favoriteShot),
      "URL 未設定の .pinned と .favorite で ⋯ メニューのピン留め行表示が異なる")
    XCTAssertTrue(
      bitmapDiffers(todayShot, favoriteShot),
      "URL 未設定の .today と .favorite で ⋯ メニューのピン留め行ラベルが異なる")

    browser.toastModel.clear()
    browser.popoverModel.moreMenuActions.onTogglePin()
    XCTAssertEqual(browser.popoverState, .moreMenu, "ピン留め解除後も ⋯ メニューを維持する")
    XCTAssertEqual(
      session.store.tab(id: pinnedTab.id)?.section, .today,
      "URL 未設定の .pinned タブを ⋯ メニューから .today へ降格できる")
    XCTAssertEqual(
      browser.toastModel.message, browser.localization.string(.browserToastUnpinned))

    // 降格直後（URL 未設定 .today）に再実行しても昇格せずトーストも出ない。
    browser.toastModel.clear()
    browser.popoverModel.moreMenuActions.onTogglePin()
    XCTAssertEqual(session.store.tab(id: pinnedTab.id)?.section, .today)
    XCTAssertNil(browser.toastModel.message)
    browser.closePopover()
  }

  private func assertUnderlyingHandoffPinnedTabDemotionGuard(
    in hosted: Hosted, spaceId: UUID, pageURL: URL
  ) throws {
    let browser = hosted.browser
    let session = browser.session
    let pinnedTab = try XCTUnwrap(
      session.openTab(in: spaceId, section: .pinned, url: pageURL, activate: true))
    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    pumpMain(until: { finishes >= 1 }, timeout: 5, "背後ページ読込完了")

    XCTAssertTrue(session.setExternalHandoffHost("handoff.example", enabled: true))
    browser.load(URL(string: "https://handoff.example/doc")!)
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, true)

    browser.openPopover(.moreMenu)
    browser.toastModel.clear()
    browser.toggleActiveTabPin()
    XCTAssertEqual(
      session.store.tab(id: pinnedTab.id)?.section, .pinned,
      "背後ページ付き案内カード表示中の .pinned タブは降格不可")
    XCTAssertNil(browser.toastModel.message)
    browser.closePopover()

    // 対の確認: 背後ページへ戻れば通常どおり .today へ降格できる。
    XCTAssertTrue(session.goBack())
    XCTAssertNil(session.activeHandoffState)
    browser.toggleActiveTabPin()
    XCTAssertEqual(session.store.tab(id: pinnedTab.id)?.section, .today)
    XCTAssertEqual(
      browser.toastModel.message, browser.localization.string(.browserToastUnpinned))
  }

  private func captureMoreMenuSnapshot(
    browser: BrowserLayerView, window: OrbeWindowFake
  ) throws -> NSBitmapImageRep {
    browser.openPopover(.moreMenu)
    flush(window)
    nextTurn()
    flush(window)
    return try renderViewSnapshot(browser.popoverHost)
  }
}
