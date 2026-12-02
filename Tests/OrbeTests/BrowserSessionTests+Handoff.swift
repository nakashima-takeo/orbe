import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserSession` 向け自動転送テストの共通フィクスチャ。
@MainActor
private final class HandoffSessionFixture {
  let store = BrowserStore.inMemory(language: .ja)
  let fakeServices = BrowserToolsServicesFake()
  let session: BrowserSession
  var finishes = 0

  init(externalHost: String) {
    session = BrowserSession(store: store, services: fakeServices)
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.onActiveNavigationFinish = { [weak self] in self?.finishes += 1 }
    XCTAssertTrue(session.setExternalHandoffHost(externalHost, enabled: true))
  }
}

/// `BrowserSession` のブラウザ内自動転送・案内カード寿命管理・受動表示・タブ単位バイパス・
/// WebKit リダイレクト／`target=_blank`／クロスオリジン iframe 遮断保護・サブフレーム非インターセプト・
/// 裏 WebView 抑止を守る。
extension BrowserSessionTests {
  /// 能動遷移（`load`）・受動表示（再起動後・`⌘⇧T` 復元）・外部起動失敗時状態維持・
  /// タブ離脱およびブラウザ閉鎖→再開放の寿命管理・振る舞いベースのタブ単位バイパス・
  /// ルール再 ON および `setSpaceProfile` によるバイパス消去を守る。
  func testHandoffActivePassiveLifecycleProfileChangeAndTabBypass() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/watch": "<!doctype html><title>Watch</title><p>ok</p>",
      "/origin": "<!doctype html><title>Origin</title><p>origin</p>",
    ])
    defer { server.stop() }
    let watchURL = server.url(for: "/watch")
    let originURL = server.url(for: "/origin")
    let fx = HandoffSessionFixture(externalHost: "127.0.0.1")

    // 1. 受動表示（閉鎖中保存タブ開放）: WebKit 非生成・外部自動起動なし。
    //    外部起動失敗時は openedExternally == false のまま、成功で true になる。
    let savedTab = try XCTUnwrap(fx.session.openTab(url: watchURL, activate: true))
    fx.session.setBrowserOpen(true)
    XCTAssertTrue(fx.session.runtimes.isEmpty, "受動表示では WebKit を materialize しない")
    XCTAssertTrue(fx.fakeServices.openedExternalURLs.isEmpty, "受動表示では外部ブラウザを自動起動しない")
    XCTAssertEqual(
      fx.session.activeHandoffState,
      BrowserHandoffState(
        url: watchURL, host: "127.0.0.1", openedExternally: false, hasUnderlyingPage: false,
        isPendingBackgroundRedirect: false))

    fx.fakeServices.openExternalResult = false
    XCTAssertNil(fx.session.openActivePageExternally(), "外部ブラウザ起動失敗時は nil")
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, false, "失敗時は起動済みへ変えない")
    fx.fakeServices.openExternalResult = true
    XCTAssertEqual(fx.session.openActivePageExternally(), watchURL)
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, true)
    XCTAssertEqual(fx.fakeServices.openedExternalURLs, [watchURL, watchURL])

    // 2. ブラウザ閉鎖→再開放とタブ離脱の寿命管理（ルール ON なら受動再評価、ルール OFF なら通常読込）。
    fx.session.setBrowserOpen(false)
    XCTAssertNil(fx.session.handoffStates[savedTab.id], "ブラウザ閉鎖で一時起動済みカードを片付ける")
    fx.session.setBrowserOpen(true)
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, false, "再開放時は受動待機")
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, 2)

    let otherTab = try XCTUnwrap(fx.session.openTab(url: nil, activate: true))
    XCTAssertNil(fx.session.handoffStates[savedTab.id], "離脱したタブの一時カードは消去される")
    XCTAssertTrue(fx.session.setExternalHandoffHost("127.0.0.1", enabled: false))
    let beforeSavedLoad = fx.finishes
    XCTAssertTrue(fx.session.selectTab(savedTab.id))
    XCTAssertNil(fx.session.activeHandoffState, "ルール解除後に戻ると幽霊カードを出さない")
    pumpMain(until: { fx.finishes > beforeSavedLoad }, timeout: 5, "ルール解除後の通常読込完了")

    // 3〜5. ⌘⇧T 受動復元・振る舞いベースのタブ単位バイパス・ルール再 ON と setSpaceProfile での消去。
    try assertReopenTabBypassReEnableAndProfileChange(
      fx: fx, savedTab: savedTab, otherTab: otherTab, watchURL: watchURL, originURL: originURL)
  }

  private func assertReopenTabBypassReEnableAndProfileChange(
    fx: HandoffSessionFixture, savedTab: BrowserTab, otherTab: BrowserTab,
    watchURL: URL, originURL: URL
  ) throws {
    let extBeforeReopen = fx.fakeServices.openedExternalURLs.count
    XCTAssertTrue(fx.session.closeTab(savedTab.id, recordClosed: true))
    XCTAssertTrue(fx.session.setExternalHandoffHost("127.0.0.1", enabled: true))
    let restored = try XCTUnwrap(fx.session.reopenClosedTab())
    XCTAssertNil(fx.session.runtimes[restored.id])
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, extBeforeReopen, "⌘⇧T 復元で無断起動しない")

    // 当該タブは実際に WebKit で読込完了し、別タブは自動転送。ルール再 ON で再自動転送へ戻る。
    let beforeBypassLoad = fx.finishes
    XCTAssertTrue(fx.session.openActiveHandoffInApp())
    XCTAssertNil(fx.session.activeHandoffState)
    pumpMain(until: { fx.finishes > beforeBypassLoad }, timeout: 5, "バイパスタブで実際に WebKit 読込完了")
    XCTAssertEqual(fx.session.runtimes[restored.id]?.committedURL, watchURL)

    XCTAssertTrue(fx.session.selectTab(otherTab.id))
    XCTAssertTrue(fx.session.load(watchURL))
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, true, "別タブは引き続き自動転送")
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, extBeforeReopen + 1)

    XCTAssertTrue(fx.session.setExternalHandoffHost("127.0.0.1", enabled: false))
    XCTAssertTrue(fx.session.setExternalHandoffHost("127.0.0.1", enabled: true))
    XCTAssertTrue(fx.session.selectTab(restored.id))
    XCTAssertTrue(fx.session.load(watchURL))
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, true, "ルール再 ON でバイパス消去")
    XCTAssertEqual(fx.session.activeHandoffState?.hasUnderlyingPage, true)

    // バイパス生存中に setSpaceProfile → ランタイムとバイパスが消去され再自動転送および受動再評価へ戻る。
    XCTAssertTrue(fx.session.openActiveHandoffInApp())
    let beforeBypassAgain = fx.finishes
    XCTAssertTrue(fx.session.load(originURL))
    pumpMain(until: { fx.finishes > beforeBypassAgain }, timeout: 5, "バイパス中タブの再読込")
    let activeSpace = try XCTUnwrap(fx.store.activeSpace)
    let altProfile = try XCTUnwrap(fx.store.profiles.first { $0.id != activeSpace.profileId })
    let extBeforeProfile = fx.fakeServices.openedExternalURLs.count
    XCTAssertTrue(fx.session.setSpaceProfile(activeSpace.id, profileId: altProfile.id))
    XCTAssertNil(fx.session.runtimes[restored.id])
    XCTAssertTrue(fx.session.load(watchURL))
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, true, "プロファイル変更でバイパス消去")
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, extBeforeProfile + 1)

    let prevProfile = try XCTUnwrap(fx.store.profiles.first { $0.id != altProfile.id })
    XCTAssertTrue(fx.session.selectTab(otherTab.id))
    XCTAssertTrue(fx.session.setSpaceProfile(activeSpace.id, profileId: prevProfile.id))
    XCTAssertNil(fx.session.runtimes[otherTab.id])
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, false, "再構築時は受動待機のみ")
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, extBeforeProfile + 1)
  }

  /// WebKit の 302 リダイレクト（裏ページあり／なし）・`target="_blank"`・同一オリジン iframe 転送・
  /// クロスオリジン iframe 遮断の非迂回・サブフレーム非インターセプト・裏 WebView／JS ダイアログ保護・
  /// `goBack()` 非フォールスルー・背景リダイレクト待機とルール解除調停を守る。
  func testWebKitInterceptRedirectTargetBlankCrossOriginBlockAndUnderlyingProtection() throws {
    let extServer = try LocalLoopbackHTTPServer(routes: [
      "/ext": "<!doctype html><title>Ext</title><p>ext</p>",
      "/subframe": "<!doctype html><script>parent.postMessage('subframe-loaded', '*');</script>",
    ])
    defer { extServer.stop() }
    let extURL = URL(string: "http://localhost:\(extServer.port)/ext")!
    let extSubframeURL = URL(string: "http://localhost:\(extServer.port)/subframe")!

    let originServer = try LocalLoopbackHTTPServer(responses: [
      "/home": .html("<!doctype html><title>Origin</title><p>origin</p>"),
      "/jump": .redirect(extURL.absoluteString),
    ])
    defer { originServer.stop() }

    let fx = HandoffSessionFixture(externalHost: "localhost")
    fx.session.setBrowserOpen(true)

    let homeURL = originServer.url(for: "/home")
    XCTAssertTrue(fx.session.load(homeURL))
    pumpMain(until: { fx.finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let tabId = try XCTUnwrap(fx.store.activeTab?.id)
    let runtime = try XCTUnwrap(fx.session.activeRuntime)
    pumpMain(until: { fx.store.tab(id: tabId)?.title == "Origin" }, timeout: 5, "元ページタイトル同期")

    // 1. 302 リダイレクト捕捉・JS ダイアログ取消・裏 WebView 保護・goBack 復帰。
    try assertRedirectAndUnderlyingProtection(
      fx: fx, runtime: runtime, homeURL: homeURL,
      jumpURL: originServer.url(for: "/jump"), extURL: extURL)

    // 2. メインフレーム target=_blank・背景リダイレクト待機（維持/解除調停）・裏無し 302 捕捉。
    let tab2 = try assertTargetBlankBackgroundAndUncommittedRedirect(
      fx: fx, runtime: runtime, jumpURL: originServer.url(for: "/jump"), extURL: extURL)

    // 3. サブフレーム非インターセプト・クロスオリジン iframe 遮断の非迂回・同一オリジン iframe 転送。
    try assertSubframeAndIframePopupBoundaries(
      fx: fx, tabId: tab2.id, extURL: extURL, extSubframeURL: extSubframeURL)

    // 4. 裏ページなし案内カード中の goBack() 非フォールスルー（同期確認＋対の確かめ）。
    try assertGoBackDoesNotFallThroughWhenHandoffHasNoUnderlyingPage(
      fx: fx, originServer: originServer, extURL: extURL)
  }

  private func assertRedirectAndUnderlyingProtection(
    fx: HandoffSessionFixture, runtime: BrowserTabRuntime,
    homeURL: URL, jumpURL: URL, extURL: URL
  ) throws {
    let tabId = runtime.tabId
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    defer { runtime.webView.navigationDelegate = runtime }

    var dialogCancelled = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "bg"), originHost: "127.0.0.1") {
      if $0 == .cancel { dialogCancelled = true }
    }
    runtime.load(jumpURL)
    pumpMain(until: { fx.session.activeHandoffState != nil }, timeout: 5, "302 リダイレクトで案内カード表示")
    XCTAssertTrue(dialogCancelled, "案内カード出現時に待機中 JS ダイアログをキャンセルする")
    XCTAssertEqual(fx.session.activeHandoffState?.url, extURL)
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, true)
    XCTAssertEqual(fx.session.activeHandoffState?.hasUnderlyingPage, true)
    XCTAssertEqual(fx.store.tab(id: tabId)?.url, homeURL, "裏ページあり時は DB の tab.url を上書きしない")
    XCTAssertEqual(fx.fakeServices.openedExternalURLs, [extURL])

    // 裏 WebView からの自律タイトル変化と自律遷移を遮断し、カードと DB を無傷に保つ。
    let decisionsBefore = spy.decisions.count
    let startsBefore = spy.provisionalStartCount
    runtime.webView.evaluateJavaScript("document.title = 'Mutated'; location.href = '/home';")
    pumpMain(
      until: {
        runtime.webView.title == "Mutated"
          && spy.decisions.dropFirst(decisionsBefore).contains {
            $0.url?.path == "/home" && $0.policy == .cancel
          }
      }, timeout: 5, "裏 WebView のタイトル到達と自律遷移キャンセル観測")
    nextTurn()
    XCTAssertEqual(spy.provisionalStartCount, startsBefore, "裏遷移は provisional 開始へ進まない")
    XCTAssertEqual(fx.session.activeHandoffState?.url, extURL, "カード状態は破壊されない")
    XCTAssertEqual(fx.store.tab(id: tabId)?.title, "Origin", "カード表示中は裏のタイトル変化を DB へ書かない")
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, 1)

    fx.session.goBack()
    XCTAssertNil(fx.session.activeHandoffState, "goBack() で案内カードを閉じる")
    XCTAssertEqual(runtime.committedURL, homeURL)
  }

  private func assertTargetBlankBackgroundAndUncommittedRedirect(
    fx: HandoffSessionFixture, runtime: BrowserTabRuntime, jumpURL: URL, extURL: URL
  ) throws -> BrowserTab {
    let originTabId = runtime.tabId
    runtime.webView.evaluateJavaScript(
      """
      (() => {
        const a = document.createElement('a');
        a.href = '\(extURL.absoluteString)'; a.target = '_blank';
        document.body.appendChild(a); a.click();
      })()
      """)
    pumpMain(until: { fx.session.activeHandoffState != nil }, timeout: 5, "target=_blank で案内カード表示")
    XCTAssertEqual(fx.session.activeHandoffState?.url, extURL)
    XCTAssertEqual(fx.session.activeHandoffState?.hasUnderlyingPage, true)
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, 2)
    fx.session.goBack()
    XCTAssertNil(fx.session.activeHandoffState)

    // 背景タブでのリダイレクト待機: 再選択時にルール ON なら待機確定、ルール OFF なら破棄。
    let tab2 = try XCTUnwrap(fx.session.openTab(url: nil, activate: true))
    runtime.load(jumpURL)
    pumpMain(until: { fx.session.handoffStates[originTabId] != nil }, timeout: 5, "背景リダイレクト捕捉")
    XCTAssertEqual(fx.session.handoffStates[originTabId]?.openedExternally, false)
    XCTAssertEqual(fx.session.handoffStates[originTabId]?.isPendingBackgroundRedirect, true)
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, 2, "背景リダイレクトでは外部起動しない")
    XCTAssertTrue(fx.session.selectTab(originTabId))
    XCTAssertEqual(fx.session.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(fx.session.activeHandoffState?.isPendingBackgroundRedirect, false)

    XCTAssertTrue(fx.session.selectTab(tab2.id))
    runtime.load(jumpURL)
    pumpMain(until: { fx.session.handoffStates[originTabId] != nil }, timeout: 5, "背景リダイレクト再捕捉")
    XCTAssertTrue(fx.session.setExternalHandoffHost("localhost", enabled: false))
    XCTAssertTrue(fx.session.selectTab(originTabId))
    XCTAssertNil(fx.session.activeHandoffState, "ルール OFF 後に戻ると背景待機カードは破棄される")
    XCTAssertTrue(fx.session.setExternalHandoffHost("localhost", enabled: true))

    // 裏ページなし（未コミットタブ）での 302 リダイレクト: DB の tab.url を更新し離脱で未コミット runtime 破棄。
    let freshTab = try XCTUnwrap(fx.session.openTab(url: nil, activate: true))
    XCTAssertTrue(fx.session.load(jumpURL))
    pumpMain(until: { fx.session.activeHandoffState != nil }, timeout: 5, "未コミットタブの 302 捕捉")
    XCTAssertEqual(fx.session.activeHandoffState?.hasUnderlyingPage, false)
    XCTAssertEqual(fx.store.tab(id: freshTab.id)?.url, extURL, "裏ページなし時は DB の tab.url を更新")
    XCTAssertTrue(fx.session.selectTab(tab2.id))
    XCTAssertNil(fx.session.runtimes[freshTab.id], "裏ページなしカード離脱で未コミット runtime を破棄")

    // 未到達空タブでの背景リダイレクト捕捉 → ルール OFF → 復帰で未コミット runtime 破棄と新 runtime 実読込。
    try assertUncommittedBackgroundRedirectRuleOffReloadsFreshRuntime(
      session: fx.session, tab2: tab2, jumpURL: jumpURL, extURL: extURL)
    return tab2
  }

  private func assertSubframeAndIframePopupBoundaries(
    fx: HandoffSessionFixture, tabId: UUID, extURL: URL, extSubframeURL: URL
  ) throws {
    let crossServer = try LocalLoopbackHTTPServer(routes: [
      "/cross-child": Self.iframeClickHTML(href: extURL, ack: "cross-clicked")
    ])
    defer { crossServer.stop() }
    let hostServer = try LocalLoopbackHTTPServer(routes: [
      "/same-child": Self.iframeClickHTML(href: extURL, ack: "same-clicked"),
      "/host": """
      <!doctype html><title>Host</title>
      <script>window.__msgs=[];window.addEventListener('message',e=>window.__msgs.push(e.data));</script>
      <iframe id='regSub' src='\(extSubframeURL.absoluteString)'></iframe>
      <iframe id='cross' src='http://localhost:\(crossServer.port)/cross-child'></iframe>
      <iframe id='same' src='/same-child'></iframe>
      """,
    ])
    defer { hostServer.stop() }

    XCTAssertTrue(fx.session.selectTab(tabId))
    let beforeCross = fx.fakeServices.openedExternalURLs.count
    let beforeFinish = fx.finishes
    XCTAssertTrue(fx.session.load(hostServer.url(for: "/host")))
    pumpMain(until: { fx.finishes > beforeFinish }, timeout: 5, "iframe ホスト読込完了")
    let webView = try XCTUnwrap(fx.session.activeRuntime?.webView)

    // 1. 登録済みホストのサブフレームは自動転送にインターセプトされずページ内で読み込める。
    pumpMain(
      until: { self.evalStringArray("window.__msgs", in: webView).contains("subframe-loaded") },
      timeout: 5, "登録ホストのサブフレームが通常読込される")
    XCTAssertNil(fx.session.activeHandoffState)
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, beforeCross)

    // 2. クロスオリジン iframe からの実 <a target="_blank"> クリックは同一オリジン検証で遮断され外部へ迂回しない。
    webView.evaluateJavaScript(
      "document.getElementById('cross').contentWindow.postMessage('go','*');")
    pumpMain(
      until: { self.evalStringArray("window.__msgs", in: webView).contains("cross-clicked") },
      timeout: 5, "クロスオリジン iframe が実際にリンクをクリックした")
    XCTAssertTrue(
      holds(for: 0.2) {
        fx.session.activeHandoffState == nil
          && fx.fakeServices.openedExternalURLs.count == beforeCross
      }, "クロスオリジン iframe の target=_blank で外部ブラウザを迂回起動しない")

    // 3. 対の検証: 同一オリジン iframe からの <a target="_blank"> は createWebViewWith 通過後に外部転送される。
    webView.evaluateJavaScript(
      "document.getElementById('same').contentWindow.postMessage('go','*');")
    pumpMain(until: { fx.session.activeHandoffState != nil }, timeout: 5, "同一オリジン iframe からの外部転送")
    XCTAssertEqual(fx.session.activeHandoffState?.url, extURL)
    XCTAssertEqual(fx.session.activeHandoffState?.hasUnderlyingPage, true)
    XCTAssertEqual(fx.fakeServices.openedExternalURLs.count, beforeCross + 1)
    fx.session.goBack()
    XCTAssertNil(fx.session.activeHandoffState)
  }

  private static func iframeClickHTML(href: URL, ack: String) -> String {
    """
    <!doctype html><a id='go' href='\(href.absoluteString)' target='_blank'>g</a>
    <script>window.addEventListener('message',()=>{
      document.getElementById('go').click();
      parent.postMessage('\(ack)','*');
    });</script>
    """
  }

  private func evalStringArray(_ expr: String, in webView: WKWebView) -> [String] {
    var result: [String]?
    var done = false
    webView.evaluateJavaScript(expr) { value, _ in
      result = value as? [String]
      done = true
    }
    _ = waitUntil(2) { done }
    return result ?? []
  }

  private func assertGoBackDoesNotFallThroughWhenHandoffHasNoUnderlyingPage(
    fx: HandoffSessionFixture, originServer: LocalLoopbackHTTPServer, extURL: URL
  ) throws {
    let tab = try XCTUnwrap(fx.session.openTab(url: nil, activate: true))
    let firstURL = originServer.url(for: "/home")
    let secondURL = originServer.url(for: "/home?step=2")

    let beforeFirst = fx.finishes
    XCTAssertTrue(fx.session.load(firstURL))
    pumpMain(until: { fx.finishes > beforeFirst }, timeout: 5, "1 ページ目読込")
    let beforeSecond = fx.finishes
    XCTAssertTrue(fx.session.load(secondURL))
    pumpMain(until: { fx.finishes > beforeSecond }, timeout: 5, "2 ページ目読込")
    let runtime = try XCTUnwrap(fx.session.runtimes[tab.id])
    XCTAssertTrue(runtime.canGoBack, "前提: 裏ランタイムは戻る履歴を持つ")

    // 裏ページなしカード表示中は goBack() が同期的に無視され、裏ランタイムの遷移を開始しない。
    fx.session.handoffStates[tab.id] = BrowserHandoffState(
      url: extURL, host: "localhost", openedExternally: true, hasUnderlyingPage: false,
      isPendingBackgroundRedirect: false)
    fx.session.goBack()
    XCTAssertFalse(runtime.isProvisionalNavigation, "案内カード表示中の goBack() は裏遷移を開始しない")
    XCTAssertEqual(fx.session.activeHandoffState?.url, extURL, "裏ページなしカードは goBack() で閉じない")
    XCTAssertEqual(runtime.committedURL, secondURL)

    // 対の確かめ: カードが無い同じタブで goBack() を呼ぶと、待たずにその直後で戻る遷移が始まる。
    fx.session.handoffStates.removeValue(forKey: tab.id)
    fx.session.goBack()
    XCTAssertTrue(
      runtime.isProvisionalNavigation,
      "対の確かめ: 通常時の goBack() が待たずに isProvisionalNavigation を立てなくなれば上段の同期判定も成り立たない")
  }
}
