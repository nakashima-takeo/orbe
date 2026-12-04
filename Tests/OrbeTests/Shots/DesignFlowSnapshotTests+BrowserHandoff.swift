import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 外部ブラウザ自動転送トグル（`⋯` メニュー ON）と案内カードの視覚確認カット。
extension DesignFlowSnapshotTests {
  /// `⋯` メニューの「常に外部ブラウザで開く」トグル ON 状態（Dark / Light）。
  func captureMoreMenuAlwaysExternalOnShots(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    let domain = try XCTUnwrap(browser.session.activeHandoffDomain)
    XCTAssertTrue(browser.session.setExternalHandoffHost(domain, enabled: true))
    defer { _ = browser.session.setExternalHandoffHost(domain, enabled: false) }
    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
      window.appearance = NSAppearance(named: appearance)
      try writeBrowserShot(
        stage: stage, browser: browser, captureWeb: true, idx: &idx,
        label: "more_menu_always_ext_on_\(suffix)")
    }
  }

  /// 外部転送案内カード（通常幅 Dark / Light・狭幅 320pt `hasUnderlyingPage: true`・トグル OFF 切替 Dark）。
  func captureHandoffCardShots(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    let originalTabId = try XCTUnwrap(browser.session.store.activeTab?.id)
    let host = "www.netflix.com"
    let targetURL = try XCTUnwrap(
      URL(string: "https://www.netflix.com/watch/80192098?trackId=255824129"))
    var tempTabIds: [UUID] = []
    XCTAssertTrue(browser.session.setExternalHandoffHost(host, enabled: true))
    defer {
      // 未生成の外部 URL タブへ一時フォーカスが移って実通信が走るのを防ぐため、先に元のタブへ戻してから閉じる。
      _ = browser.session.selectTab(originalTabId)
      for id in tempTabIds {
        _ = browser.session.closeTab(id, recordClosed: false)
      }
      _ = browser.session.setExternalHandoffHost(host, enabled: false)
      browser.setSheetRatio(BrowserResizeSession.defaultRatio)
      window.appearance = NSAppearance(named: .darkAqua)
    }

    // 1. 通常右シート（55%）Dark / Light（外部起動済み・hasUnderlyingPage: false）
    let cardTab = try XCTUnwrap(browser.session.openTab())
    tempTabIds.append(cardTab.id)
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(BrowserResizeSession.defaultRatio)
    browser.setSidebarOpen(false)
    browser.setFocused(true)
    XCTAssertTrue(browser.session.load(targetURL))
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertEqual(browser.session.activeHandoffState?.openedExternally, true)
    XCTAssertEqual(browser.session.activeHandoffState?.hasUnderlyingPage, false)
    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
      window.appearance = NSAppearance(named: appearance)
      try writeBrowserShot(
        stage: stage, browser: browser, captureWeb: false, idx: &idx,
        label: "handoff_card_sheet_\(suffix)")
    }

    // 2. 狭幅右シート 320pt（hasUnderlyingPage: true・アクション縦積み・戻るボタン付き、Dark）
    window.appearance = NSAppearance(named: .darkAqua)
    let underlyingTab = try XCTUnwrap(browser.session.openTab())
    tempTabIds.append(underlyingTab.id)
    loadBrowserFixturePage(in: browser)
    browser.setSheetRatio(320.0 / 1100.0)
    XCTAssertTrue(browser.session.load(targetURL))
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertEqual(browser.session.activeHandoffState?.hasUnderlyingPage, true)
    try writeBrowserShot(
      stage: stage, browser: browser, captureWeb: false, idx: &idx,
      label: "handoff_card_narrow_320_dark")

    // 3. 待機状態へ戻った後、カード上トグル OFF で見出し・ボタン文言が切り替わる状態（Dark）
    browser.setSheetRatio(BrowserResizeSession.defaultRatio)
    XCTAssertTrue(browser.session.selectTab(cardTab.id))
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertEqual(browser.session.activeHandoffState?.openedExternally, false)
    XCTAssertTrue(browser.session.setExternalHandoffHost(host, enabled: false))
    try writeBrowserShot(
      stage: stage, browser: browser, captureWeb: false, idx: &idx,
      label: "handoff_card_rule_off_dark")
  }
}
