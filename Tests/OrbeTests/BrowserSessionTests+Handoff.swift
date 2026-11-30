import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserSession` のブラウザ内自動転送・案内カード寿命管理・受動表示・タブ単位バイパス・
/// WebKit リダイレクト／`target=_blank`／クロスオリジン iframe 遮断保護・裏 WebView 抑止を守る。
extension BrowserSessionTests {
  /// 能動遷移（`load`）・受動表示（再起動後・`⌘⇧T` 復元）・タブ離脱・ルール解除再表示・`setSpaceProfile`・
  /// タブ単位バイパスとルール再 ON 化時のバイパス一括消去を守る。
  func testHandoffActivePassiveLifecycleProfileChangeAndTabBypass() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/watch": "<!doctype html><title>Watch</title><p>ok</p>"
    ])
    defer { server.stop() }
    let watchURL = server.url(for: "/watch")

    let store = BrowserStore.inMemory(language: .ja)
    let fakeServices = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fakeServices)
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: true))

    // 1. 受動表示（閉鎖中に保存されたタブを開放で表示）: WebKit 非生成・外部自動起動なし。
    let savedTab = try XCTUnwrap(session.openTab(url: watchURL, activate: true))
    session.setBrowserOpen(true)
    XCTAssertTrue(session.runtimes.isEmpty, "受動表示では WebKit を materialize しない")
    XCTAssertTrue(fakeServices.openedExternalURLs.isEmpty, "受動表示では外部ブラウザを自動起動しない")
    XCTAssertEqual(
      session.activeHandoffState,
      BrowserHandoffState(
        url: watchURL, host: "127.0.0.1", openedExternally: false, hasUnderlyingPage: false,
        isPendingBackgroundRedirect: false))

    // 待機カードから明示的に外部起動すると openedExternally が true になる。
    XCTAssertEqual(session.openActivePageExternally(), watchURL)
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true)
    XCTAssertEqual(fakeServices.openedExternalURLs, [watchURL])

    // 2. タブ離脱で一時カードが掃除され、他所でルール OFF にして戻ると幽霊カードを残さず通常読込へ移る。
    let otherTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertNil(session.handoffStates[savedTab.id], "離脱したタブの一時カードは消去される")
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: false))
    XCTAssertTrue(session.selectTab(savedTab.id))
    XCTAssertNil(session.activeHandoffState, "ルール解除後に戻ると幽霊カードを出さない")
    XCTAssertNotNil(session.runtimes[savedTab.id], "通常読み込みへ移る")

    // 3. ⌘⇧T 復元（受動表示）も WebKit 非生成・外部無断起動なし。
    XCTAssertTrue(session.closeTab(savedTab.id, recordClosed: true))
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: true))
    let restored = try XCTUnwrap(session.reopenClosedTab())
    XCTAssertNil(session.runtimes[restored.id])
    XCTAssertEqual(session.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(fakeServices.openedExternalURLs.count, 1, "⌘⇧T 復元で外部ブラウザを無断起動しない")

    // 4. 今回だけ Orbe 内で開く（タブ単位バイパス）: 当該タブのみ許可・別タブは自動転送・再 ON でバイパス消去。
    XCTAssertTrue(session.openActiveHandoffInApp())
    XCTAssertNil(session.activeHandoffState)
    XCTAssertTrue(session.bypassedHandoffHostsByTab[restored.id]?.contains("127.0.0.1") == true)
    XCTAssertNotNil(session.runtimes[restored.id])

    XCTAssertTrue(session.selectTab(otherTab.id))
    XCTAssertTrue(session.load(watchURL))
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true, "能動遷移では外部起動してカード表示")
    XCTAssertEqual(fakeServices.openedExternalURLs.count, 2)

    // ルール OFF → 再 ON で全タブのバイパス集合を除去する。
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: false))
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: true))
    XCTAssertNil(session.bypassedHandoffHostsByTab[restored.id], "ルール再 ON でバイパスを消去")

    // 5. setSpaceProfile で対象タブのカードとバイパスが掃除され新プロファイルで再評価される。
    let activeSpace = try XCTUnwrap(store.activeSpace)
    let altProfile = try XCTUnwrap(store.profiles.first { $0.id != activeSpace.profileId })
    XCTAssertTrue(session.setSpaceProfile(activeSpace.id, profileId: altProfile.id))
    XCTAssertNil(session.runtimes[otherTab.id])
    XCTAssertEqual(
      session.activeHandoffState?.openedExternally, false,
      "プロファイル変更後は受動再評価で待機カードを再構築し外部起動しない")
    XCTAssertEqual(fakeServices.openedExternalURLs.count, 2)
  }

  /// WebKit のメインフレーム遷移・302 リダイレクト・`target="_blank"` のインターセプト、
  /// クロスオリジン iframe ポップアップ遮断の非迂回、裏ページ保護・`goBack()` 復帰・背景リダイレクト待機を守る。
  func testWebKitInterceptRedirectTargetBlankCrossOriginBlockAndUnderlyingProtection() throws {
    let extServer = try LocalLoopbackHTTPServer(routes: [
      "/ext": "<!doctype html><title>Ext</title><p>ext</p>"
    ])
    defer { extServer.stop() }
    let extURL = URL(string: "http://localhost:\(extServer.port)/ext")!

    let originServer = try LocalLoopbackHTTPServer(responses: [
      "/home": .html("<!doctype html><title>Origin</title><p>origin</p>"),
      "/jump": .redirect(extURL.absoluteString),
    ])
    defer { originServer.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let fakeServices = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fakeServices)
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)
    XCTAssertTrue(session.setExternalHandoffHost("localhost", enabled: true))

    var finishes = 0
    session.onActiveNavigationFinish = { finishes += 1 }
    let homeURL = originServer.url(for: "/home")
    XCTAssertTrue(session.load(homeURL))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let tabId = try XCTUnwrap(store.activeTab?.id)
    let runtime = try XCTUnwrap(session.activeRuntime)
    pumpMain(until: { store.tab(id: tabId)?.title == "Origin" }, timeout: 5, "元ページタイトル同期")

    // 1. コミット済み元ページからの 302 リダイレクト → 外部起動＋hasUnderlyingPage＋裏 WebView 保護＋goBack 復帰。
    runtime.load(originServer.url(for: "/jump"))
    pumpMain(until: { session.activeHandoffState != nil }, timeout: 5, "302 リダイレクトで案内カード表示")
    XCTAssertEqual(session.activeHandoffState?.url, extURL)
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true)
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, true)
    XCTAssertEqual(store.tab(id: tabId)?.url, homeURL, "裏ページあり時は DB の tab.url を上書きしない")
    XCTAssertEqual(fakeServices.openedExternalURLs, [extURL])

    runtime.webView.evaluateJavaScript("document.title = 'Mutated'; location.href = '/home';")
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(session.activeHandoffState?.url, extURL, "カード状態は破壊されない")
    XCTAssertEqual(store.tab(id: tabId)?.title, "Origin", "カード表示中は裏のタイトル変化を DB へ書かない")
    XCTAssertEqual(fakeServices.openedExternalURLs.count, 1)

    session.goBack()
    XCTAssertNil(session.activeHandoffState, "goBack() で案内カードを閉じる")
    XCTAssertEqual(runtime.committedURL, homeURL)

    // 2. メインフレームからの target=_blank と背景タブのリダイレクト待機。
    let tab2 = try assertTargetBlankAndBackgroundRedirect(
      session: session, runtime: runtime,
      jumpURL: originServer.url(for: "/jump"), extURL: extURL, fakeServices: fakeServices)

    // 3. クロスオリジン iframe からの window.open は同一オリジン検証で遮断され外部転送を迂回起動しない。
    try assertCrossOriginPopupDoesNotBypassToExternalHandoff(
      session: session, tabId: tab2.id, extURL: extURL, fakeServices: fakeServices,
      finishes: { finishes })

    // 4. 裏ページなし（hasUnderlyingPage == false）の案内カード表示中は goBack() が裏ランタイムへフォールスルーしない。
    try assertGoBackDoesNotFallThroughWhenHandoffHasNoUnderlyingPage(
      session: session, originServer: originServer, extURL: extURL, finishes: { finishes })
  }

  private func assertGoBackDoesNotFallThroughWhenHandoffHasNoUnderlyingPage(
    session: BrowserSession, originServer: LocalLoopbackHTTPServer, extURL: URL,
    finishes: () -> Int
  ) throws {
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let firstURL = originServer.url(for: "/home")
    let secondURL = originServer.url(for: "/home?step=2")

    let beforeFirst = finishes()
    XCTAssertTrue(session.load(firstURL))
    pumpMain(until: { finishes() > beforeFirst }, timeout: 5, "1 ページ目読込")
    let beforeSecond = finishes()
    XCTAssertTrue(session.load(secondURL))
    pumpMain(until: { finishes() > beforeSecond }, timeout: 5, "2 ページ目読込")
    let runtime = try XCTUnwrap(session.runtimes[tab.id])
    XCTAssertTrue(runtime.canGoBack, "前提: 裏ランタイムは戻る履歴を持つ")

    session.handoffStates[tab.id] = BrowserHandoffState(
      url: extURL, host: "localhost", openedExternally: true, hasUnderlyingPage: false,
      isPendingBackgroundRedirect: false)
    session.goBack()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    XCTAssertEqual(session.activeHandoffState?.url, extURL, "裏ページなしカードは goBack() で閉じない")
    XCTAssertEqual(
      runtime.committedURL, secondURL, "案内カード表示中の goBack() は裏ランタイムへフォールスルーしない")
  }

  private func assertTargetBlankAndBackgroundRedirect(
    session: BrowserSession, runtime: BrowserTabRuntime,
    jumpURL: URL, extURL: URL, fakeServices: BrowserToolsServicesFake
  ) throws -> BrowserTab {
    let originTabId = runtime.tabId
    runtime.webView.evaluateJavaScript(
      """
      (() => {
        const a = document.createElement('a');
        a.href = '\(extURL.absoluteString)';
        a.target = '_blank';
        document.body.appendChild(a);
        a.click();
      })()
      """)
    pumpMain(until: { session.activeHandoffState != nil }, timeout: 5, "target=_blank で案内カード表示")
    XCTAssertEqual(session.activeHandoffState?.url, extURL)
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, true)
    XCTAssertEqual(fakeServices.openedExternalURLs.count, 2)
    session.goBack()
    XCTAssertNil(session.activeHandoffState)

    let tab2 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    runtime.load(jumpURL)
    pumpMain(until: { session.handoffStates[originTabId] != nil }, timeout: 5, "背景タブのリダイレクト捕捉")
    XCTAssertEqual(session.handoffStates[originTabId]?.openedExternally, false)
    XCTAssertEqual(session.handoffStates[originTabId]?.isPendingBackgroundRedirect, true)
    XCTAssertEqual(fakeServices.openedExternalURLs.count, 2, "背景リダイレクトでは外部起動しない")
    XCTAssertTrue(session.selectTab(originTabId))
    XCTAssertEqual(session.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(session.activeHandoffState?.isPendingBackgroundRedirect, false)
    return tab2
  }

  private func assertCrossOriginPopupDoesNotBypassToExternalHandoff(
    session: BrowserSession, tabId: UUID, extURL: URL, fakeServices: BrowserToolsServicesFake,
    finishes: () -> Int
  ) throws {
    let crossServer = try LocalLoopbackHTTPServer(routes: [
      "/iframe-child":
        "<!doctype html><script>window.open('\(extURL.absoluteString)', '_blank');</script>"
    ])
    defer { crossServer.stop() }
    let hostServer = try LocalLoopbackHTTPServer(routes: [
      "/host":
        "<!doctype html><title>Host</title><iframe src='http://localhost:\(crossServer.port)/iframe-child'></iframe>"
    ])
    defer { hostServer.stop() }

    XCTAssertTrue(session.selectTab(tabId))
    let beforeCross = fakeServices.openedExternalURLs.count
    let beforeFinish = finishes()
    XCTAssertTrue(session.load(hostServer.url(for: "/host")))
    pumpMain(until: { finishes() > beforeFinish }, timeout: 5, "クロスオリジン iframe ホスト読込")
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    XCTAssertNil(session.activeHandoffState, "クロスオリジン iframe のポップアップで案内カードを出さない")
    XCTAssertEqual(
      fakeServices.openedExternalURLs.count, beforeCross,
      "クロスオリジン iframe のポップアップで外部ブラウザを迂回起動しない")
  }
}
