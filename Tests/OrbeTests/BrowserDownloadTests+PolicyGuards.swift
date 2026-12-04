import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// サブフレーム `<a download>` での外部自動転送ホスト遮断、および `decideDestinationUsing` での
/// ポリシー遮断（失敗通知非発火・`.cancelled`・枠非リーク）を守る。
extension BrowserDownloadTests {
  /// 同一オリジン iframe 内の外部自動転送ホスト宛て `<a download>` がダウンロードへすり抜けず
  /// 外部転送案内カードへ捕捉され、さらに `decideDestinationUsing` でも非許可 URL を即座に
  /// ポリシーキャンセル（失敗通知非発火・同時上限枠解放）することを守る。
  func testSubframeAnchorDownloadInterceptsExternalHostAndDecideDestinationRejectsDisallowedURL()
    throws
  {
    try assertSubframeAnchorDownloadInterceptsExternalHandoffHost()
    try assertDecideDestinationUsingBlocksDisallowedPolicyURL()
  }

  private func assertSubframeAnchorDownloadInterceptsExternalHandoffHost() throws {
    let mainServer = try LocalLoopbackHTTPServer(responses: [
      "/main": .html("<!doctype html><body><iframe id='same' src='/child'></iframe></body>"),
      "/child": .html(
        """
        <!doctype html><body>
          <a id='dl' href='/secret.bin' download='secret.bin'>dl</a>
          <script>window.addEventListener('message', (e) => {
            if (e.data === 'go') document.getElementById('dl').click();
          });</script>
        </body>
        """),
      "/secret.bin": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"secret.bin\"")],
        body: Data("ext-payload".utf8)),
    ])
    defer { mainServer.stop() }
    let secretURL = mainServer.url(for: "/secret.bin")

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)

    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let runtime = try XCTUnwrap(session.ensureRuntime(for: tab))
    loadPageAndWait(runtime, url: mainServer.url(for: "/main"))

    // 外部転送ルールを有効化した状態で同一オリジン iframe 内の <a download> を発火する。
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: true))
    runtime.webView.evaluateJavaScript(
      "document.getElementById('same').contentWindow.postMessage('go', '*')")
    pumpMain(
      until: { session.activeHandoffState?.url == secretURL }, timeout: 5,
      "同一オリジン iframe の外部転送ホスト宛て <a download> が案内カードへ捕捉される")
    XCTAssertEqual(fake.openedExternalURLs, [secretURL])
    XCTAssertTrue(session.downloadManager.items.isEmpty, "外部転送捕捉時はダウンロードを開始しない")
  }

  private func assertDecideDestinationUsingBlocksDisallowedPolicyURL() throws {
    let server = try LocalLoopbackHTTPServer(responses: ["/hang": .hang])
    defer { server.stop() }
    let hangURL = server.url(for: "/hang")

    let manager = BrowserDownloadManager()
    let profileId = UUID()
    var failedCount = 0
    manager.onDownloadFailed = { _ in failedCount += 1 }

    let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    var obtained: WKDownload?
    webView.startDownload(using: URLRequest(url: hangURL)) { download in
      DispatchQueue.main.async { obtained = download }
    }
    pumpMain(until: { obtained != nil }, timeout: 5, "実 WKDownload インスタンス取得")
    let download = try XCTUnwrap(obtained)

    manager.attach(
      download, profileId: profileId, suggestedName: "policy.bin",
      shouldAllowRedirect: { _ in false })
    XCTAssertEqual(manager.activeDownloads(for: profileId).count, 1)

    let response = try XCTUnwrap(
      HTTPURLResponse(url: hangURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil))
    var decidedDestination: URL? = URL(fileURLWithPath: "/sentinel")
    var completionCalled = false
    manager.download(
      download, decideDestinationUsing: response, suggestedFilename: "policy.bin"
    ) { dest in
      decidedDestination = dest
      completionCalled = true
    }

    XCTAssertTrue(completionCalled, "decideDestinationUsing が即座に completionHandler を呼ぶ")
    XCTAssertNil(decidedDestination, "非許可 URL に対して保存先 nil を返して遮断する")
    XCTAssertEqual(manager.items.first?.state, .cancelled, "ポリシー遮断で .cancelled になる")
    XCTAssertEqual(failedCount, 0, "ポリシー遮断では失敗トースト通知を発火しない")
    XCTAssertTrue(manager.activeDownloads(for: profileId).isEmpty, "同時進行枠をリークしない")
  }
}
