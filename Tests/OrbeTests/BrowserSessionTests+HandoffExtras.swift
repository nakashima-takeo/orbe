import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 案内カード表示中の裏 `didFinish` による `onActiveNavigationFinish` 遮断、および
/// 未開始遷移保留中（`didStartProvisional == false`）に案内カードが出現したときの
/// `stopLoading()` による遷移状態解放を守る。
extension BrowserSessionTests {
  /// 確定済み裏ページでサブリソース読込継続中に案内カードを表示し、カード表示中に裏 `WKWebView` が
  /// `didFinish` へ到達しても `onActiveNavigationFinish` を発火せず、カード閉鎖後の再読込では発火する対を守る。
  func testHandoffCardSuppressesUnderlyingDidFinishAndUnstartedPendingNavigationStopsCleanly()
    throws
  {
    let slowSubresourceServer = try LocalLoopbackHTTPServer(responses: ["/slow.png": .hang])
    defer { slowSubresourceServer.stop() }
    let slowImgURL = slowSubresourceServer.url(for: "/slow.png").absoluteString
    let mainServer = try LocalLoopbackHTTPServer(responses: [
      "/page": .html(
        "<!doctype html><title>Slow</title><body><img src='\(slowImgURL)'><p>body</p></body>"),
      "/done": .html("<!doctype html><title>Done</title><p>done</p>"),
      "/next": .hang,
    ])
    defer { mainServer.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))

    var sessionFinishes = 0
    session.onActiveNavigationFinish = { sessionFinishes += 1 }

    // 1. HTML コミット済み・サブリソース未完了の状態で案内カードを表示 → サーバー切断で実 didFinish 到達。
    XCTAssertTrue(session.load(mainServer.url(for: "/page")))
    let runtime = try XCTUnwrap(session.activeRuntime)
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    defer {
      withExtendedLifetime(spy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }
    pumpMain(
      until: { runtime.committedURL == mainServer.url(for: "/page") }, timeout: 6, "HTML コミット")
    XCTAssertEqual(spy.finishCount, 0, "前提: サブリソース保留中のため未完了")

    let extURL = URL(string: "https://www.netflix.com/watch/55")!
    XCTAssertTrue(session.load(extURL))
    XCTAssertNotNil(session.activeHandoffState)

    slowSubresourceServer.stop()
    pumpMain(until: { spy.finishCount >= 1 }, timeout: 6, "裏 WebView の実 didFinish が到達する")
    XCTAssertEqual(
      sessionFinishes, 0, "案内カード表示中の裏 didFinish では onActiveNavigationFinish を発火しない")

    // 対照: カードを閉じて通常ページへ遷移すると onActiveNavigationFinish が発火する。
    XCTAssertTrue(session.dismissActiveHandoffCard())
    let doneURL = mainServer.url(for: "/done")
    XCTAssertTrue(session.load(doneURL))
    pumpMain(until: { sessionFinishes == 1 && !runtime.isLoading }, timeout: 6, "カード閉鎖後は通常通り発火")

    // 2. 未開始窓で別 URL 遷移を保留中に案内カード表示 → stopLoading() で pendingNavigation が解放される。
    try assertHandoffCardReleasesUnstartedPendingNavigation(
      session: session, runtime: runtime, spy: spy, mainServer: mainServer, extURL: extURL)

    // 3. Session 単体: カード表示中の JS ダイアログ即キャンセル・onActiveConsoleChange 遮断・
    //    および handoffStates 確定後に dialogQueue.cancelAll() される同期再入防止順序。
    try assertSessionHandoffDialogOrderAndConsoleIsolation(
      session: session, runtime: runtime, extURL: extURL)
  }

  private func assertSessionHandoffDialogOrderAndConsoleIsolation(
    session: BrowserSession, runtime: BrowserTabRuntime, extURL: URL
  ) throws {
    var consoleChanges = 0
    session.onActiveConsoleChange = { _ in consoleChanges += 1 }
    defer { session.onActiveConsoleChange = nil }

    // handoffStates 確定後に dialogQueue.cancelAll() が呼ばれることを応答コールバック内で同期検証。
    var responseWhenHandoffAppeared: BrowserJSDialogResponse?
    var handoffActiveDuringCancel = false
    var canPresentDuringCancel = true
    runtime.dialogQueue.enqueue(kind: .confirm(message: "before-card"), originHost: "127.0.0.1") {
      responseWhenHandoffAppeared = $0
      handoffActiveDuringCancel = session.activeHandoffState != nil
      canPresentDuringCancel = runtime.canPresentJSDialog?() ?? true
    }

    XCTAssertTrue(session.load(extURL))
    XCTAssertEqual(responseWhenHandoffAppeared, .cancel)
    XCTAssertTrue(handoffActiveDuringCancel, "cancelAll() 時点で既に handoffStates が確定している")
    XCTAssertFalse(
      canPresentDuringCancel, "cancelAll() の同期コールバック内で canPresentJSDialog() == false")
    XCTAssertEqual(runtime.canPresentJSDialog?(), false)

    // カード表示中の実 JS confirm() は即 false（キャンセル）で返り、キューに残らない。
    XCTAssertEqual(
      try evalJSString("String(window.confirm('blocked-while-card'))", in: runtime.webView),
      "false", "Session 単体でも案内カード表示中の実 confirm() は即キャンセルされる")
    XCTAssertNil(runtime.dialogQueue.current)

    // カード表示中の背後コンソール更新で onActiveConsoleChange を発火せず、閉鎖後は発火する対照。
    runtime.consoleLog.appendConsoleEntry(level: .error, message: "hidden-card-err")
    XCTAssertEqual(consoleChanges, 0, "案内カード表示中は onActiveConsoleChange を遮断する")
    XCTAssertTrue(session.dismissActiveHandoffCard())
    runtime.consoleLog.appendConsoleEntry(level: .error, message: "visible-after-card-err")
    XCTAssertEqual(consoleChanges, 1, "案内カード閉鎖後は onActiveConsoleChange が正常発火する")
  }

  private func assertHandoffCardReleasesUnstartedPendingNavigation(
    session: BrowserSession, runtime: BrowserTabRuntime, spy: BrowserNavigationPolicySpy,
    mainServer: LocalLoopbackHTTPServer, extURL: URL
  ) throws {
    let baseURL = try XCTUnwrap(runtime.committedURL)
    let nextURL = mainServer.url(for: "/next?pending=1")
    var deferredProceed: (@MainActor () -> Void)?
    spy.deferDecision = { action, proceed in
      guard action.request.url == nextURL else { return false }
      deferredProceed = proceed
      return true
    }
    XCTAssertTrue(session.load(nextURL))
    pumpMain(until: { deferredProceed != nil }, timeout: 5, "未開始窓で遷移アクション判定を保留")
    XCTAssertEqual(runtime.pendingNavigation?.didStartProvisional, false)

    XCTAssertTrue(session.load(extURL))
    XCTAssertNotNil(session.activeHandoffState)
    XCTAssertFalse(
      runtime.isProvisionalNavigation,
      "案内カード出現時の stopLoading() で未開始 pendingNavigation が即時解放される")
    XCTAssertEqual(runtime.lastRequestedURL, baseURL)

    spy.deferDecision = nil
    deferredProceed?()
    XCTAssertTrue(session.dismissActiveHandoffCard())

    let pushedURL = mainServer.url(for: "/done-after-handoff")
    runtime.webView.evaluateJavaScript(
      "history.pushState({}, '', '/done-after-handoff'); document.title = 'AfterHandoff';")
    pumpMain(
      until: { runtime.committedURL == pushedURL && runtime.title == "AfterHandoff" },
      timeout: 5, "案内カード閉鎖後も pushState とタイトル同期が正常継続する")
  }
}
