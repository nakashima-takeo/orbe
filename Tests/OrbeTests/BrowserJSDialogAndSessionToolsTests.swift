import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// JS ダイアログ実行トークン・キュー（単一応答・`deinit` 保険・上限 4・連続抑止・同期再入耐性）と、
/// `BrowserSession` のツール連携（サイト別表示倍率同期・クリーン URL コピー・外部起動・
/// プロファイル限定サイトデータ消去）を守る。
///
/// 壊れると何が起きるか。`WKUIDelegate` の `completionHandler` 未呼出や二重呼出でクラッシュする、
/// 連続ダイアログを抑止できない、同一サイトの開済みタブ間で倍率がずれる、あるいはサイトデータ消去で
/// 別プロファイルのログイン状態や `localStorage` が巻き添えになる。
@MainActor
final class BrowserJSDialogAndSessionToolsTests: OrbeTestCase {
  /// `BrowserJSDialogRequest` の単一応答・`deinit` キャンセル保険、および `BrowserJSDialogQueue` の
  /// 上限 4・2 件目以降抑止オプション・抑止による一括キャンセル・`onComplete` 内同期再入耐性を守る。
  func testJSDialogRequestSingleShotDeinitSafetyAndQueueRulesWithReentrancy() {
    // 1. 単一実行と deinit 安全網。
    var calls: [BrowserJSDialogResponse] = []
    let req = BrowserJSDialogRequest(
      kind: .alert(message: "hi"), originHost: "a.test", showsSuppressOption: false
    ) { calls.append($0) }
    req.complete(.ok(promptText: nil))
    req.complete(.cancel)
    XCTAssertEqual(calls, [.ok(promptText: nil)], "2 回目以降の complete は無視する")

    var deinitCancelled = false
    autoreleasepool {
      _ = BrowserJSDialogRequest(
        kind: .confirm(message: "drop"), originHost: "a.test", showsSuppressOption: false
      ) { if $0 == .cancel { deinitCancelled = true } }
    }
    XCTAssertTrue(deinitCancelled, "未応答のまま破棄されると deinit で自動キャンセルする")

    // 2. キュー上限 4・2 件目以降の showsSuppressOption・抑止有効化・resetForNewDocument。
    let queue = BrowserJSDialogQueue()
    var results: [Int: BrowserJSDialogResponse] = [:]
    for i in 1...4 {
      XCTAssertTrue(
        queue.enqueue(kind: .alert(message: "m\(i)"), originHost: "a.test") { results[i] = $0 })
    }
    XCTAssertFalse(
      queue.enqueue(kind: .alert(message: "m5"), originHost: "a.test") { results[5] = $0 },
      "5 件目は上限超過で即キャンセル")
    XCTAssertEqual(results[5], .cancel)
    XCTAssertEqual(queue.current?.showsSuppressOption, false, "1 件目は抑止チェックなし")

    queue.respondToCurrent(.ok(promptText: nil), suppressFurther: false)
    XCTAssertEqual(results[1], .ok(promptText: nil))
    XCTAssertEqual(queue.current?.showsSuppressOption, true, "同一文書 2 件目以降は抑止チェックあり")

    queue.respondToCurrent(.ok(promptText: nil), suppressFurther: true)
    XCTAssertEqual(results[2], .ok(promptText: nil))
    XCTAssertEqual(results[3], .cancel, "抑止有効化で待機中の後続も即キャンセル")
    XCTAssertEqual(results[4], .cancel)
    XCTAssertNil(queue.current)
    XCTAssertFalse(
      queue.enqueue(kind: .alert(message: "m6"), originHost: "a.test") { results[6] = $0 })
    XCTAssertEqual(results[6], .cancel)

    queue.resetForNewDocument()
    XCTAssertFalse(queue.suppressDialogsForCurrentDocument)

    // 3. onComplete 内で同期 enqueue しても新 current が上書きされない（再入耐性）。
    var reentrantCompleted = false
    queue.enqueue(kind: .alert(message: "first"), originHost: "a.test") { _ in
      queue.enqueue(kind: .alert(message: "reentrant"), originHost: "a.test") { _ in
        reentrantCompleted = true
      }
    }
    queue.respondToCurrent(.ok(promptText: nil))
    XCTAssertEqual(queue.current?.kind, .alert(message: "reentrant"))
    XCTAssertFalse(reentrantCompleted, "同期再入したダイアログが上書き破棄されていない")
    queue.cancelAll()
    XCTAssertTrue(reentrantCompleted)
  }

  /// `BrowserSession+Tools` でサイト別表示倍率（同一プロファイル同サイト 2 タブ即時同期・
  /// 他プロファイル/他ポート独立・遷移時切替）、クリーン URL コピー、外部起動、および
  /// 実 `WKWebView` でのプロファイル限定サイトデータ（Cookie + `localStorage`）消去を守る。
  func testSessionToolsSyncSiteZoomCleanCopyExternalOpenAndProfileScopedSiteDataClear() throws {
    let page = "<!doctype html><html><body><p>site</p></body></html>"
    let serverA = try LocalLoopbackHTTPServer(routes: ["/p1": page, "/p2": page])
    let serverB = try LocalLoopbackHTTPServer(routes: ["/other": page])
    defer { serverA.stop(); serverB.stop() }

    let store = BrowserStore.inMemory()
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(
      store: store, services: fake, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    defer { session.stop(flushingActiveTab: false) }

    let personal = store.profiles[0]
    let work = store.profiles[1]
    let personalSpace = try XCTUnwrap(store.freeSpaces.first { $0.profileId == personal.id })
    let workSpace = try XCTUnwrap(store.freeSpaces.first { $0.profileId == work.id })

    // 1. 同一プロファイル同サイト 2 タブ・別ポート 1 タブ・別プロファイル同サイト 1 タブを開く。
    session.selectSpace(.free(personalSpace.id))
    let pTab1 = try openAndLoad(session, url: serverA.url(for: "/p1"))
    let pTab2 = try openAndLoad(session, url: serverA.url(for: "/p2"))
    let pOtherPort = try openAndLoad(session, url: serverB.url(for: "/other"))
    session.selectSpace(.free(workSpace.id))
    let wTab1 = try openAndLoad(session, url: serverA.url(for: "/p1"))

    // 2. personal で serverA を 125% にすると、personal の同サイト 2 タブだけ即同期される。
    session.selectSpace(.free(personalSpace.id))
    session.selectTab(pTab1.tabId)
    XCTAssertEqual(session.setActiveSiteZoom(125), 125)
    XCTAssertEqual(pTab1.webView.pageZoom, 1.25, accuracy: 0.001)
    XCTAssertEqual(pTab2.webView.pageZoom, 1.25, accuracy: 0.001, "同一プロファイル同サイトへ即時同期")
    XCTAssertEqual(pOtherPort.webView.pageZoom, 1.0, accuracy: 0.001, "別ポートへは波及しない")
    XCTAssertEqual(wTab1.webView.pageZoom, 1.0, accuracy: 0.001, "別プロファイルへは波及しない")

    // 別サイトへ遷移すると 100% へ戻り、元のサイトへ戻ると保存済み 125% が再適用される。
    loadAndWait(pTab1, url: serverB.url(for: "/other"))
    XCTAssertEqual(pTab1.webView.pageZoom, 1.0, accuracy: 0.001)
    loadAndWait(pTab1, url: serverA.url(for: "/p1"))
    XCTAssertEqual(pTab1.webView.pageZoom, 1.25, accuracy: 0.001)

    // 3. クリーン URL コピーと外部ブラウザ起動（非 HTTP 拒否含む）。
    let tracked = URL(
      string: "\(serverA.url(for: "/p1").absoluteString)?keep=1&utm_source=x&fbclid=y#top")!
    loadAndWait(pTab1, url: tracked)
    let copied = session.copyActiveCleanURL()
    XCTAssertEqual(copied?.absoluteString, "\(serverA.url(for: "/p1").absoluteString)?keep=1#top")
    XCTAssertEqual(fake.copiedTexts.last, copied?.absoluteString)
    XCTAssertEqual(session.openActivePageExternally(), tracked)
    XCTAssertEqual(fake.openedExternalURLs.last, tracked)
    XCTAssertFalse(fake.openExternalURL(URL(string: "file:///etc/hosts")!), "非 HTTP URL は拒否")

    // 4. プロファイル限定サイトデータ消去: personal だけ Cookie + localStorage が消え、work は無傷。
    assertProfileScopedSiteDataClear(session: session, personalTab: pTab1, workTab: wTab1)
  }

  private func assertProfileScopedSiteDataClear(
    session: BrowserSession, personalTab: BrowserTabRuntime, workTab: BrowserTabRuntime
  ) {
    evalJS(
      personalTab.webView,
      "document.cookie = 'sid=personal; path=/'; localStorage.setItem('k', 'p');")
    evalJS(workTab.webView, "document.cookie = 'sid=work; path=/'; localStorage.setItem('k', 'w');")
    XCTAssertEqual(evalString(personalTab.webView, "localStorage.getItem('k')"), "p")
    XCTAssertEqual(evalString(workTab.webView, "localStorage.getItem('k')"), "w")

    var clearedHost: String?
    session.clearSiteDataForActiveTab { clearedHost = $0 }
    pumpMain(until: { clearedHost != nil }, timeout: 5, "personal のサイトデータ消去完了")
    XCTAssertNotNil(clearedHost)

    // 同一 WebView で再読込後、personal の Cookie/localStorage は消え work は残る。
    XCTAssertEqual(evalString(personalTab.webView, "document.cookie"), "")
    XCTAssertEqual(evalString(personalTab.webView, "localStorage.getItem('k') ?? ''"), "")
    XCTAssertTrue(evalString(workTab.webView, "document.cookie").contains("sid=work"))
    XCTAssertEqual(evalString(workTab.webView, "localStorage.getItem('k')"), "w")
  }

  private func openAndLoad(_ session: BrowserSession, url: URL) throws -> BrowserTabRuntime {
    let tab = try XCTUnwrap(session.openTab(url: nil))
    let runtime = try XCTUnwrap(session.materializeRuntime(for: tab))
    loadAndWait(runtime, url: url)
    return runtime
  }

  private func loadAndWait(_ runtime: BrowserTabRuntime, url: URL) {
    var finished = false
    runtime.onNavigationFinish = { finished = true }
    runtime.load(url)
    pumpMain(until: { finished }, timeout: 5, "\(url.absoluteString) 読込完了")
  }

  private func evalJS(_ webView: WKWebView, _ script: String) {
    var done = false
    webView.evaluateJavaScript(script, in: nil, in: .page) { _ in
      DispatchQueue.main.async { done = true }
    }
    pumpMain(until: { done }, timeout: 5, "JS 実行完了")
  }

  private func evalString(_ webView: WKWebView, _ expr: String) -> String {
    var result: String?
    webView.evaluateJavaScript(expr, in: nil, in: .page) { res in
      DispatchQueue.main.async {
        if case .success(let val) = res { result = val as? String ?? "" } else { result = "" }
      }
    }
    pumpMain(until: { result != nil }, timeout: 5, "JS 文字列取得")
    return result ?? ""
  }
}
