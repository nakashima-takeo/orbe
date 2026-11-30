import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` の Apple Handoff 6 経路同期（key 得失・モード変更・めくり・overlay・
/// 確定済みページ／ローカル HTML／案内カード変化・停止時 invalidate）と、右シート＋端末焦点中の公開維持を守る。
extension WindowControllerBrowserTests {
  @MainActor
  func testAppleHandoffSyncsAcrossKeyOverlayPeekModeCommittedPageAndStop() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/local": "<!doctype html><title>Local</title><p>hi</p>"
    ])
    defer { server.stop() }

    let dir = TestScratch.caseDir.appendingPathComponent("apple-handoff", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "main", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)])
      ], window: window)
    let publisher = try XCTUnwrap(wc.browserHandoffPublisher as? BrowserHandoffPublisherFake)
    window.isKey = true
    wc.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))

    // 1. ローカル HTML（架空の公開 baseURL 付き）と 127.0.0.1 は Handoff 公開しない。
    wc.setBrowserMode(.sheet, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.loadHTMLString(
      "<p>local</p>", baseURL: URL(string: "https://docs.orbe.dev/fake-local"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "ローカル HTML 読込完了")
    XCTAssertNil(publisher.currentPayload, "isLocalHTML == true は公開しない")

    wc.browserView.load(server.url(for: "/local"))
    pumpMain(until: { finishes >= 2 }, timeout: 5, "127.0.0.1 読込完了")
    XCTAssertNil(publisher.currentPayload, "127.0.0.1 はローカル専用ホストとして除外")

    // 2. 公開 HTTP(S) の確定済みページ → 右シート表示中は端末へ焦点が移っても公開し続ける。
    let runtime = try XCTUnwrap(wc.browserSession.activeRuntime)
    let publicURL = URL(string: "https://docs.orbe.dev/browser/routing")!
    runtime.committedPage = BrowserTabRuntime.CommittedPage(url: publicURL, isLocalHTML: false)
    runtime.title = "Routing Spec"
    wc.browserView.syncActiveRuntimeState(runtime)
    XCTAssertEqual(
      publisher.currentPayload,
      BrowserHandoffActivityPayload(url: publicURL, title: "Routing Spec"))

    let termSurface = try XCTUnwrap(wc.activeTab?.surface)
    window.makeFirstResponder(termSurface)
    XCTAssertFalse(wc.browserView.focusIsInside)
    XCTAssertEqual(
      publisher.currentPayload?.url, publicURL, "右シート表示中は端末焦点中でも Handoff 公開を維持")

    // 3. タイトル更新・オーバーレイ・めくり・key 喪失・案内カード・モード閉鎖・stop の全経路を検証。
    assertHandoffWithdrawAndRestorePaths(
      wc: wc, window: window, runtime: runtime, publisher: publisher, publicURL: publicURL)
  }

  @MainActor
  private func assertHandoffWithdrawAndRestorePaths(
    wc: WindowController, window: OrbeWindowFake, runtime: BrowserTabRuntime,
    publisher: BrowserHandoffPublisherFake, publicURL: URL
  ) {
    // オーバーレイ表示で取り下げ、解除で復帰。
    wc.model.overlay = .help
    XCTAssertNil(publisher.currentPayload, "オーバーレイ表示中は取り下げる")
    wc.model.overlay = .none
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "オーバーレイ閉鎖で復帰")

    // ⌥ めくり中は取り下げ、めくり解除で復帰。
    let option = OptionHoldDriver(wc)
    option.hold()
    XCTAssertTrue(wc.browserPeeking)
    XCTAssertNil(publisher.currentPayload, "めくり中は取り下げる")
    option.send([])
    XCTAssertFalse(wc.browserPeeking)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "めくり解除で復帰")

    // 窓非前面で取り下げ、前面復帰で再公開。
    window.isKey = false
    wc.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
    XCTAssertNil(publisher.currentPayload, "窓が非前面になると取り下げる")
    window.isKey = true
    wc.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "窓の前面復帰で再公開")

    // 案内カード表示中は裏ページを Handoff へ漏らさない。
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("www.netflix.com", enabled: true))
    wc.browserView.load(URL(string: "https://www.netflix.com/watch")!)
    XCTAssertTrue(wc.browserView.isShowingHandoffCard)
    XCTAssertNil(publisher.currentPayload, "案内カード表示中は裏ページ URL を公開しない")
    wc.browserView.goBack()
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "裏ページ復帰で再公開")

    // ブラウザ閉鎖で取り下げ、再開放で復帰。
    wc.setBrowserMode(.closed, animated: false)
    XCTAssertNil(publisher.currentPayload, "ブラウザ閉鎖で取り下げる")
    wc.setBrowserMode(.full, animated: false)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "再開放で再公開")

    // 停止時に invalidate が呼ばれ、その後に遅延通知や key 復帰が走っても再公開されない。
    let prevInvalidates = publisher.invalidateCount
    let prevHistoryCount = publisher.history.count
    wc.stopBrowserSession()
    XCTAssertEqual(publisher.invalidateCount, prevInvalidates + 1)
    XCTAssertNil(publisher.currentPayload)

    window.isKey = false
    window.isKey = true
    wc.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
    wc.model.overlay = .help
    wc.model.overlay = .none
    wc.browserView.syncActiveRuntimeState(runtime)
    XCTAssertNil(publisher.currentPayload, "stopBrowserSession 後は Apple Handoff を再公開しない")
    XCTAssertEqual(
      publisher.history.count, prevHistoryCount, "stop 後の同期では update せず invalidate に留める")
  }
}
