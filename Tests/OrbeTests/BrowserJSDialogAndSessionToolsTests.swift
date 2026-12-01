import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// JS ダイアログキュー（単一応答・`deinit` 保険・上限 4・連続抑止・サニタイズ・オリジン導出・
/// 同期再入耐性・`WKUIDelegate` 実結線・ライフサイクル解放）と、`BrowserSession` のツール連携
/// （サイト別表示倍率同期・空タブ初回適用・クリーン URL コピー・外部起動・プロファイル限定サイトデータ消去）を守る。
///
/// 壊れると何が起きるか。`WKUIDelegate` の `completionHandler` 未呼出や二重呼出でクラッシュする、
/// クロスオリジン iframe や長大本文で偽装・フリーズする、連続ダイアログを抑止できない、
/// 同一サイトの開済みタブ間で倍率がずれる、あるいはサイトデータ消去で別プロファイルが巻き添えになる。
@MainActor
final class BrowserJSDialogAndSessionToolsTests: OrbeTestCase {
  /// `BrowserJSDialogQueue` の単一応答・`deinit` キャンセル保険・上限 4・2 件目以降抑止・
  /// `onComplete` 内同期再入耐性・2,048 文字上限＆Bidi/制御文字サニタイズ・モデル状態遷移を守る。
  func testJSDialogQueueRulesDeinitSafetySanitizationAndOverlayModel() {
    // 1. キュー破棄時の deinit 安全網（active + pending 全件が 1 回ずつ .cancel）。
    var activeCalls: [BrowserJSDialogResponse] = []
    var pendingCalls: [BrowserJSDialogResponse] = []
    autoreleasepool {
      let dropped = BrowserJSDialogQueue()
      dropped.enqueue(kind: .confirm(message: "a"), originHost: "a.test") { activeCalls.append($0) }
      dropped.enqueue(kind: .alert(message: "b"), originHost: "a.test") { pendingCalls.append($0) }
    }
    XCTAssertEqual(activeCalls, [.cancel], "未応答の active が deinit で自動キャンセルする")
    XCTAssertEqual(pendingCalls, [.cancel], "未応答の pending も deinit で自動キャンセルする")

    // 2. 上限 4・2 件目以降 showsSuppressOption・単一応答・抑止有効化・resetForNewDocument・同期再入耐性。
    let queue = BrowserJSDialogQueue()
    var results: [Int: [BrowserJSDialogResponse]] = [:]
    for i in 1...4 {
      XCTAssertTrue(
        queue.enqueue(kind: .alert(message: "m\(i)"), originHost: "a.test") {
          results[i, default: []].append($0)
        })
    }
    XCTAssertFalse(
      queue.enqueue(kind: .alert(message: "m5"), originHost: "a.test") {
        results[5, default: []].append($0)
      }, "5 件目は上限超過で即キャンセル")
    XCTAssertEqual(results[5], [.cancel])
    XCTAssertEqual(queue.current?.showsSuppressOption, false)

    queue.respondToCurrent(.ok(promptText: nil), suppressFurther: false)
    XCTAssertEqual(results[1], [.ok(promptText: nil)])
    XCTAssertEqual(queue.current?.showsSuppressOption, true)

    queue.respondToCurrent(.ok(promptText: nil), suppressFurther: true)
    XCTAssertEqual(results[2], [.ok(promptText: nil)])
    XCTAssertEqual(results[3], [.cancel])
    XCTAssertEqual(results[4], [.cancel])
    XCTAssertNil(queue.current)
    XCTAssertFalse(
      queue.enqueue(kind: .alert(message: "m6"), originHost: "a.test") {
        results[6, default: []].append($0)
      })
    XCTAssertEqual(results[6], [.cancel])
    queue.cancelAll()
    queue.resetForNewDocument()
    XCTAssertFalse(queue.suppressDialogsForCurrentDocument)
    for i in 1...6 {
      XCTAssertEqual(results[i]?.count, 1, "m\(i) の応答コールバックは厳密に 1 回のみ")
    }

    assertJSDialogReentrantSingleCompletion(in: queue)
  }

  private func assertJSDialogReentrantSingleCompletion(in queue: BrowserJSDialogQueue) {
    var firstCalls: [BrowserJSDialogResponse] = []
    var reentrantCalls: [BrowserJSDialogResponse] = []
    queue.enqueue(kind: .alert(message: "first"), originHost: "a.test") { resp in
      firstCalls.append(resp)
      queue.enqueue(kind: .alert(message: "reentrant"), originHost: "a.test") { inner in
        reentrantCalls.append(inner)
      }
    }
    queue.respondToCurrent(.ok(promptText: nil))
    XCTAssertEqual(firstCalls, [.ok(promptText: nil)])
    XCTAssertEqual(queue.current?.kind, .alert(message: "reentrant"))
    XCTAssertTrue(reentrantCalls.isEmpty)
    queue.cancelAll()
    queue.cancelAll()
    XCTAssertEqual(reentrantCalls, [.cancel], "cancelAll 重複でも単一応答を保つ")

    // onComplete 内から同期的に cancelAll() を再入しても二重完了しない。
    var syncCancelCalls: [BrowserJSDialogResponse] = []
    queue.enqueue(kind: .alert(message: "sync-cancel"), originHost: "a.test") { resp in
      syncCancelCalls.append(resp)
      queue.cancelAll()
    }
    queue.respondToCurrent(.ok(promptText: nil))
    queue.cancelAll()
    XCTAssertEqual(syncCancelCalls, [.ok(promptText: nil)], "onComplete 内同期 cancelAll 再入で二重完了しない")
  }

  /// 本文・`defaultText` の 2,048 文字上限と Bidi・制御文字・行区切りサニタイズ、走査打ち切り、
  /// 発信元オリジン導出、および `BrowserJSDialogOverlayModel` の状態遷移を守る。
  func testJSDialogSanitizationOriginFormattingAndOverlayModelState() {
    let queue = BrowserJSDialogQueue()
    let longMessage =
      "line1\r\nline2\u{2028}sep1\u{2029}sep2\u{202E}rtl\u{0000}\u{0007}"
      + String(repeating: "x", count: 5000)
    let longDefault = "val\n\t\u{2028}\u{2029}\u{202E}ok" + String(repeating: "y", count: 5000)
    queue.enqueue(
      kind: .prompt(message: longMessage, defaultText: longDefault), originHost: ""
    ) { _ in }
    let current = queue.current
    XCTAssertNil(current?.originHost, "空オリジンは汎用表示のため nil へ正規化する")
    if case .prompt(let msg, let def)? = current?.kind {
      XCTAssertEqual(msg.unicodeScalars.count, BrowserJSDialogKind.maxTextLength)
      XCTAssertTrue(
        msg.hasPrefix("line1\nline2\nsep1\nsep2rtl"),
        "message は CR/LF/LS/PS を \\n へ統一し Bidi・制御文字を除去する")
      XCTAssertFalse(msg.contains("\u{202E}"))
      XCTAssertFalse(msg.contains("\u{0000}"))
      XCTAssertEqual(def.unicodeScalars.count, BrowserJSDialogKind.maxTextLength)
      XCTAssertTrue(def.hasPrefix("valok"), "defaultText は改行・タブ・LS/PS・Bidi を除去する")
    } else {
      XCTFail("prompt presentation が生成されていない")
    }
    queue.cancelAll()

    // Bidi 連打が limit * 4 を超えた時点で走査を打ち切り、後続文字列で CPU を消費しない。
    let bidiFlood =
      String(repeating: "\u{202E}", count: BrowserJSDialogKind.maxTextLength * 4 + 10) + "tail"
    queue.enqueue(kind: .alert(message: bidiFlood), originHost: "a.test") { _ in }
    XCTAssertEqual(queue.current?.kind, .alert(message: ""))
    queue.cancelAll()

    assertDialogOriginFormattingAndOverlayModel()
  }

  private func assertDialogOriginFormattingAndOverlayModel() {
    // WKSecurityOrigin 導出: 非既定ポート保持・既定ポート省略・IPv6 整形・opaque/非 HTTP の nil。
    XCTAssertEqual(
      BrowserTabRuntime.dialogOriginHost(protocol: "https", host: "Example.COM.", port: 443),
      "example.com")
    XCTAssertEqual(
      BrowserTabRuntime.dialogOriginHost(protocol: "http", host: "127.0.0.1", port: 8080),
      "127.0.0.1:8080")
    XCTAssertEqual(
      BrowserTabRuntime.dialogOriginHost(protocol: "http", host: "::1", port: 3000),
      "[::1]:3000")
    XCTAssertEqual(
      BrowserTabRuntime.dialogOriginHost(protocol: "https", host: "[::1]", port: 443),
      "[::1]")
    XCTAssertNil(BrowserTabRuntime.dialogOriginHost(protocol: "", host: "", port: 0))
    XCTAssertNil(BrowserTabRuntime.dialogOriginHost(protocol: "null", host: "", port: 0))
    XCTAssertNil(BrowserTabRuntime.dialogOriginHost(protocol: "file", host: "localhost", port: 0))

    // BrowserJSDialogOverlayModel の confirm / cancel / suppressFurther 伝播と nil 時無操作。
    let model = BrowserJSDialogOverlayModel()
    var recorded: [(BrowserJSDialogResponse, Bool)] = []
    model.onRespond = { recorded.append(($0, $1)) }
    let p1 = BrowserJSDialogPresentation(
      id: UUID(), kind: .prompt(message: "q", defaultText: "init"),
      originHost: "a.test", showsSuppressOption: true)
    let p2 = BrowserJSDialogPresentation(
      id: UUID(), kind: .confirm(message: "c"), originHost: nil, showsSuppressOption: true)
    model.present(p1)
    XCTAssertEqual(model.promptText, "init")
    XCTAssertFalse(model.suppressFurther)
    model.promptText = "edited"
    model.suppressFurther = true
    model.confirmCurrent()
    XCTAssertEqual(recorded.last?.0, .ok(promptText: "edited"))
    XCTAssertEqual(recorded.last?.1, true)
    model.present(p2)
    XCTAssertEqual(model.promptText, "")
    XCTAssertFalse(model.suppressFurther, "別ダイアログ提示時に suppressFurther をリセットする")
    model.suppressFurther = true
    model.cancelCurrent()
    XCTAssertEqual(recorded.last?.0, .cancel)
    XCTAssertEqual(recorded.last?.1, true)
    let countBeforeNil = recorded.count
    model.present(nil)
    model.confirmCurrent()
    model.cancelCurrent()
    XCTAssertEqual(recorded.count, countBeforeNil, "未提示時は confirmCurrent / cancelCurrent が無操作")
  }

  /// `BrowserSession+Tools` でサイト別表示倍率（同一プロファイル同サイト 2 タブ即時同期・
  /// 空タブ初回 `load` 即時適用・他プロファイル/他ポート独立・遷移時切替）、クリーン URL コピー、
  /// 外部起動（空タブ拒否含む）、および実 `WKWebView` でのプロファイル限定サイトデータ消去を守る。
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

    // 0. 空タブ・非 HTTP（file:// 拒否 / about:blank）・案内カード中の BrowserSession ツール境界ガード。
    try assertNonHTTPAndEmptyTabToolsRejected(session: session, fake: fake)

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

    // 空タブからの初回 load でも更新済み URL が ensureRuntime へ渡り、起動時点で保存済み 125% が即適用される。
    _ = try XCTUnwrap(session.openTab(url: nil))
    XCTAssertTrue(session.load(serverA.url(for: "/p1")))
    let freshRuntime = try XCTUnwrap(session.activeRuntime)
    XCTAssertEqual(
      freshRuntime.webView.pageZoom, 1.25, accuracy: 0.001,
      "空タブからの初回 load で didCommit 前に保存済み倍率が適用される")
    session.selectTab(pTab1.tabId)

    // 別サイトへ遷移すると 100% へ戻り、元のサイトへ戻ると保存済み 125% が再適用される。
    loadAndWait(pTab1, url: serverB.url(for: "/other"))
    XCTAssertEqual(pTab1.webView.pageZoom, 1.0, accuracy: 0.001)
    loadAndWait(pTab1, url: serverA.url(for: "/p1"))
    XCTAssertEqual(pTab1.webView.pageZoom, 1.25, accuracy: 0.001)

    // 3. クリーン URL コピーと外部ブラウザ起動。
    let tracked = URL(
      string: "\(serverA.url(for: "/p1").absoluteString)?keep=1&utm_source=x&fbclid=y#top")!
    loadAndWait(pTab1, url: tracked)
    let copied = session.copyActiveCleanURL()
    XCTAssertEqual(copied?.absoluteString, "\(serverA.url(for: "/p1").absoluteString)?keep=1#top")
    XCTAssertEqual(fake.copiedTexts.last, copied?.absoluteString)
    XCTAssertEqual(session.openActivePageExternally(), tracked)
    XCTAssertEqual(fake.openedExternalURLs.last, tracked)

    // 4. プロファイル限定サイトデータ消去: personal だけ Cookie + localStorage が消え、work は無傷。
    assertProfileScopedSiteDataClear(session: session, personalTab: pTab1, workTab: wTab1)
  }

  private func assertNonHTTPAndEmptyTabToolsRejected(
    session: BrowserSession, fake: BrowserToolsServicesFake
  ) throws {
    let assertAllToolsNil: (String) -> Void = { context in
      XCTAssertNil(session.copyActiveCleanURL(), "\(context): クリーン URL コピー拒否")
      XCTAssertNil(session.openActivePageExternally(), "\(context): 外部起動拒否")
      XCTAssertNil(session.setActiveSiteZoom(125), "\(context): サイト倍率変更拒否")
      var clearCallbackCalled = false
      var clearResult: String? = "sentinel"
      session.clearSiteDataForActiveTab {
        clearCallbackCalled = true
        clearResult = $0
      }
      XCTAssertTrue(clearCallbackCalled, "\(context): clearSiteData は同期 nil 応答する")
      XCTAssertNil(clearResult, "\(context): サイトデータ消去拒否")
      XCTAssertFalse(session.reloadPage(), "\(context): reloadPage 拒否")
      XCTAssertFalse(session.reloadOrStop(), "\(context): reloadOrStop 拒否")
    }

    // 1. 空タブおよび非 HTTP URL（file://）のロード要求後。
    let emptyTab = try XCTUnwrap(session.openTab(url: nil))
    assertAllToolsNil("空タブ")
    _ = session.load(URL(string: "file:///etc/hosts")!)
    XCTAssertNil(session.activeHTTPURL, "file:// ロード要求でも activeHTTPURL は nil のまま")
    assertAllToolsNil("file:// ロード要求後")

    // 2. 実 WKWebView が baseURL なし about:blank ローカル HTML を表示している状態。
    let runtime = try XCTUnwrap(session.materializeRuntime(for: emptyTab))
    var htmlFinished = false
    runtime.onNavigationFinish = { htmlFinished = true }
    runtime.loadHTMLString("<p>local-only</p>", baseURL: nil)
    pumpMain(until: { htmlFinished }, timeout: 5, "about:blank ローカル HTML 読込完了")
    runtime.onNavigationFinish = nil
    assertAllToolsNil("about:blank ローカル HTML")
    XCTAssertTrue(fake.copiedTexts.isEmpty)
    XCTAssertTrue(fake.openedExternalURLs.isEmpty)

    // 3. 外部転送案内カード表示中: hasLiveWebPage == false のため倍率・再読込は拒否される。
    XCTAssertTrue(session.setExternalHandoffHost("handoff.example", enabled: true))
    XCTAssertTrue(session.load(URL(string: "https://handoff.example/watch?utm_source=x")!))
    XCTAssertNotNil(session.activeHandoffState, "前提: 案内カードが表示中")
    XCTAssertFalse(session.hasLiveWebPage)
    XCTAssertNil(session.setActiveSiteZoom(125), "案内カード表示中はサイト倍率変更を拒否する")
    XCTAssertFalse(session.reloadPage(), "案内カード表示中は再読込を拒否する")
    XCTAssertTrue(session.closeTab(emptyTab.id, recordClosed: false))
    XCTAssertTrue(session.setExternalHandoffHost("handoff.example", enabled: false))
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

    // 消去直後の確認: personal の Cookie/localStorage は消え work は残る。
    XCTAssertEqual(evalString(personalTab.webView, "document.cookie"), "")
    XCTAssertEqual(evalString(personalTab.webView, "localStorage.getItem('k') ?? ''"), "")
    XCTAssertTrue(evalString(workTab.webView, "document.cookie").contains("sid=work"))
    XCTAssertEqual(evalString(workTab.webView, "localStorage.getItem('k')"), "w")
  }

  func openAndLoad(_ session: BrowserSession, url: URL) throws -> BrowserTabRuntime {
    let tab = try XCTUnwrap(session.openTab(url: nil))
    let runtime = try XCTUnwrap(session.materializeRuntime(for: tab))
    loadAndWait(runtime, url: url)
    return runtime
  }

  func loadAndWait(_ runtime: BrowserTabRuntime, url: URL) {
    var finished = false
    let previous = runtime.onNavigationFinish
    runtime.onNavigationFinish = {
      previous?()
      finished = true
    }
    defer { runtime.onNavigationFinish = previous }
    runtime.load(url)
    pumpMain(until: { finished }, timeout: 5, "\(url.absoluteString) 読込完了")
  }

  func evalJS(_ webView: WKWebView, _ script: String) {
    var done = false
    webView.evaluateJavaScript(script, in: nil, in: .page) { _ in
      DispatchQueue.main.async { done = true }
    }
    pumpMain(until: { done }, timeout: 5, "JS 実行完了")
  }

  func evalString(_ webView: WKWebView, _ expr: String) -> String {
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
