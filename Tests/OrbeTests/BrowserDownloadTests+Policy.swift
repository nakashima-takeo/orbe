import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 実 `WKWebView` でのダウンロード分岐ポリシー（表示不能 MIME 単独・表示可能 MIME＋`Content-Disposition: attachment`
/// 対 `inline`・`<a download>`・`blob:`/`data:` 許可・禁止スキーム遮断の `decidePolicyFor` 実到達・
/// クロスオリジンおよびサブフレームからのドライブバイダウンロード遮断）を守る。
extension BrowserDownloadTests {
  /// 表示不能 MIME 単独、表示可能 MIME（`text/csv`・`text/html`）＋`Content-Disposition: attachment` 対 `inline`、
  /// `<a download>`、`blob:`/`data:` 許可、および禁止スキーム遮断の `decidePolicyFor` 実到達を守る。
  func testRealWebViewDownloadsByMIMEAttachmentAnchorBlobDataAndBlocksDisallowedSchemes() throws {
    let expectedPayloads: [(String, Data)] = [
      ("octet-only", Data("orbe-binary-payload".utf8)),
      ("export.csv", Data("a,b\n1,2\n".utf8)),
      ("saved.html", Data("<!doctype html><p>exported</p>".utf8)),
    ]
    let server = try makePolicyTestServer(payloads: expectedPayloads)
    defer { server.stop() }

    let (session, runtime) = try makeActiveSessionWithRuntime()
    defer { session.stop(flushingActiveTab: false) }
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    defer {
      withExtendedLifetime(spy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }
    var completed: [BrowserDownloadItem] = []
    session.downloadManager.onDownloadCompleted = { completed.append($0) }

    try assertResponseDownloadAndInlineDistinction(
      runtime: runtime, spy: spy, server: server, completed: { completed },
      expectedPayloads: expectedPayloads)

    loadPageAndWait(runtime, url: server.url(for: "/page"))
    for (elementId, expectedName, expectedBody) in [
      ("ok-dl", "note.txt", Data("hello-dl".utf8)),
      ("data-dl", "from-data.txt", Data("data-ok!".utf8)),
      ("blob-dl", "from-blob.txt", Data("blob-ok!".utf8)),
    ] {
      clickElement(elementId, in: runtime.webView)
      pumpMain(
        until: { completed.contains { $0.filename == expectedName } }, timeout: 8,
        "\(elementId) が \(expectedName) として完了する")
      let item = try XCTUnwrap(completed.first { $0.filename == expectedName })
      let dest = try XCTUnwrap(item.destinationURL)
      XCTAssertTrue(dest.path.hasPrefix(TestScratch.caseDir.path))
      XCTAssertEqual(try Data(contentsOf: dest), expectedBody)
    }

    // 1. HTTP ページ上のカスタムスキーム <a download>: decidePolicyFor へ実到達し .cancel。
    let countBeforeBlocked = session.downloadManager.items.count
    clickElement("bad-dl", in: runtime.webView)
    pumpMain(
      until: {
        spy.actionDecisions.contains {
          $0.url?.scheme == "orbe-blocked" && $0.policy == .cancel
        }
      }, timeout: 5, "カスタムスキーム <a download> が decidePolicyFor へ到達し .cancel される")
    nextTurn()
    XCTAssertEqual(session.downloadManager.items.count, countBeforeBlocked)

    // 2. カスタムスキーム <a download>（shouldPerformDownload == true）と file:// 表示不能 MIME の
    //    allowedDownloadSchemes 遮断が本番 decidePolicyFor へ実到達して .cancel される。
    try assertCustomSchemeActionDownloadBlockedByAllowlist(manager: session.downloadManager)
    try assertFileOriginDownloadBlockedBySchemeAllowlist(
      runtime: runtime, spy: spy, manager: session.downloadManager)
  }

  /// クロスオリジン iframe の `<a download>` と全サブフレームの `navigationResponse` 自動ダウンロードを遮断し、
  /// 対となる同一オリジン iframe の `<a download>` は許可することをイベント駆動で守る。
  func testRealWebViewBlocksCrossOriginAndSubframeDownloadsWhileAllowingSameOriginAnchor() throws {
    let (mainServer, crossServer) = try makeSubframeDownloadServers()
    defer {
      crossServer.stop()
      mainServer.stop()
    }

    let (session, runtime) = try makeActiveSessionWithRuntime()
    defer { session.stop(flushingActiveTab: false) }
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    defer {
      withExtendedLifetime(spy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }
    var completedNames: [String] = []
    session.downloadManager.onDownloadCompleted = { completedNames.append($0.filename) }

    loadPageAndWait(runtime, url: mainServer.url(for: "/main"))

    // 1. クロスオリジン・同一オリジン双方のサブフレーム navigationResponse 自動ダウンロードは .cancel。
    pumpMain(
      until: {
        spy.responseDecisions.contains {
          $0.url?.path == "/cross-auto" && !$0.isForMainFrame && $0.policy == .cancel
        }
          && spy.responseDecisions.contains {
            $0.url?.path == "/same-auto" && !$0.isForMainFrame && $0.policy == .cancel
          }
      }, timeout: 6, "サブフレームの navigationResponse ダウンロードはクロス・同一オリジンとも .cancel される")
    XCTAssertTrue(session.downloadManager.items.isEmpty)

    // 2. クロスオリジン iframe の <a download> は shouldPerformDownload 実到達で .cancel。
    runtime.webView.evaluateJavaScript(
      "document.getElementById('cross').contentWindow.postMessage('go', '*')",
      completionHandler: nil)
    pumpMain(
      until: {
        spy.actionDecisions.contains {
          $0.url?.path == "/cross-file" && $0.shouldPerformDownload && !$0.isMainFrameSource
            && $0.policy == .cancel
        }
      }, timeout: 6, "クロスオリジン iframe の <a download> が decidePolicyFor で .cancel される")
    nextTurn()
    XCTAssertTrue(session.downloadManager.items.isEmpty)

    // 3. 対の確かめ: 同一オリジン iframe の <a download> は .download で許可保存される。
    runtime.webView.evaluateJavaScript(
      "document.getElementById('same').contentWindow.postMessage('go', '*')",
      completionHandler: nil)
    pumpMain(
      until: { completedNames.contains("same.txt") }, timeout: 8,
      "同一オリジン iframe の <a download> は許可され保存完了する")
    XCTAssertEqual(session.downloadManager.items.map(\.filename), ["same.txt"])
  }

  // MARK: - 補助

  private func makePolicyTestServer(payloads: [(String, Data)]) throws -> LocalLoopbackHTTPServer {
    let byName = Dictionary(uniqueKeysWithValues: payloads)
    let pageHTML = """
      <!doctype html><html><body>
        <a id='ok-dl' href='/text-file' download='note.txt'>ok</a>
        <a id='data-dl' href='data:text/plain;base64,ZGF0YS1vayE=' download='from-data.txt'>data</a>
        <a id='blob-dl' download='from-blob.txt'>blob</a>
        <a id='bad-dl' href='orbe-blocked://launch/file.bin' download='blocked.bin'>bad</a>
        <script>
          document.getElementById('blob-dl').href =
            URL.createObjectURL(new Blob(['blob-ok!'], { type: 'text/plain' }));
        </script>
      </body></html>
      """
    return try LocalLoopbackHTTPServer(responses: [
      "/page": .html(pageHTML),
      "/octet-only": .response(
        status: "200 OK", contentType: "application/octet-stream",
        body: byName["octet-only"] ?? Data()),
      "/export.csv": .response(
        status: "200 OK", contentType: "text/csv; charset=utf-8",
        headers: [("Content-Disposition", "attachment; filename=\"export.csv\"")],
        body: byName["export.csv"] ?? Data()),
      "/saved.html": .response(
        status: "200 OK", contentType: "text/html; charset=utf-8",
        headers: [("Content-Disposition", "ATTACHMENT; filename=\"saved.html\"")],
        body: byName["saved.html"] ?? Data()),
      "/inline.html": .response(
        status: "200 OK", contentType: "text/html; charset=utf-8",
        headers: [("Content-Disposition", "inline; filename=\"attachment.html\"")],
        body: Data("<!doctype html><title>Inline</title><p>shown</p>".utf8)),
      "/text-file": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("hello-dl".utf8)),
    ])
  }

  private func makeSubframeDownloadServers() throws -> (
    LocalLoopbackHTTPServer, LocalLoopbackHTTPServer
  ) {
    let crossServer = try LocalLoopbackHTTPServer(responses: [
      "/cross-frame": .html(
        """
        <!doctype html><body>
          <a id='dl' href='/cross-file' download='cross.txt'>x</a>
          <script>window.addEventListener('message', (e) => {
            if (e.data === 'go') document.getElementById('dl').click();
          });</script>
        </body>
        """),
      "/cross-file": .response(
        status: "200 OK", contentType: "text/plain", body: Data("cross".utf8)),
      "/cross-auto": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"cross-auto.bin\"")],
        body: Data("auto".utf8)),
    ])
    let crossOrigin = "http://127.0.0.1:\(crossServer.port)"
    let mainServer = try LocalLoopbackHTTPServer(responses: [
      "/main": .html(
        """
        <!doctype html><body>
          <iframe id='cross' src='\(crossOrigin)/cross-frame'></iframe>
          <iframe id='same' src='/same-frame'></iframe>
          <iframe id='cross-auto' src='\(crossOrigin)/cross-auto'></iframe>
          <iframe id='same-auto' src='/same-auto'></iframe>
        </body>
        """),
      "/same-frame": .html(
        """
        <!doctype html><body>
          <a id='dl' href='/same-file' download='same.txt'>s</a>
          <script>window.addEventListener('message', (e) => {
            if (e.data === 'go') document.getElementById('dl').click();
          });</script>
        </body>
        """),
      "/same-file": .response(
        status: "200 OK", contentType: "text/plain", body: Data("same-ok".utf8)),
      "/same-auto": .response(
        status: "200 OK", contentType: "text/csv",
        headers: [("Content-Disposition", "attachment; filename=\"same-auto.csv\"")],
        body: Data("a,b".utf8)),
    ])
    return (mainServer, crossServer)
  }

  private func assertResponseDownloadAndInlineDistinction(
    runtime: BrowserTabRuntime, spy: BrowserNavigationPolicySpy, server: LocalLoopbackHTTPServer,
    completed: () -> [BrowserDownloadItem], expectedPayloads: [(String, Data)]
  ) throws {
    for (path, expectedName) in [
      ("/octet-only", "octet-only"), ("/export.csv", "export.csv"), ("/saved.html", "saved.html"),
    ] {
      runtime.load(server.url(for: path))
      pumpMain(
        until: { completed().contains { $0.filename == expectedName } && !runtime.isLoading },
        timeout: 8, "\(path) がダウンロード完了し読み込み状態も解除される")
      let responseDecision = try XCTUnwrap(
        spy.responseDecisions.last { $0.url?.path == path }, "\(path) の navigationResponse 判定")
      XCTAssertEqual(responseDecision.policy, .download)
      if path != "/octet-only" {
        XCTAssertTrue(
          responseDecision.canShowMIMEType, "前提: \(path) は表示可能 MIME で attachment 分岐を通る")
      }
    }
    for (name, payload) in expectedPayloads {
      let item = try XCTUnwrap(completed().first { $0.filename == name })
      let dest = try XCTUnwrap(item.destinationURL)
      XCTAssertEqual(try Data(contentsOf: dest), payload)
    }

    let countBeforeInline = completed().count
    loadPageAndWait(runtime, url: server.url(for: "/inline.html"))
    let inlineDecision = try XCTUnwrap(
      spy.responseDecisions.last { $0.url?.path == "/inline.html" })
    XCTAssertEqual(inlineDecision.policy, .allow)
    XCTAssertEqual(completed().count, countBeforeInline)
  }

  /// テスト用 `WKURLSchemeHandler` 登録済みの一時 `WKWebView` でカスタムスキーム同一オリジン `<a download>` の
  /// `shouldPerformDownload == true` を実発火させ、本番 `decidePolicyFor` の `allowedDownloadSchemes` 遮断を守る。
  private func assertCustomSchemeActionDownloadBlockedByAllowlist(
    manager: BrowserDownloadManager
  ) throws {
    let isolatedRuntime = BrowserTabRuntime(
      tabId: UUID(), profileId: UUID(), dataStore: .nonPersistent())
    isolatedRuntime.onDownloadRequested = { download, name in
      manager.attach(download, profileId: isolatedRuntime.profileId, suggestedName: name)
    }
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let handler = CustomSchemeDownloadHandler()
    config.setURLSchemeHandler(handler, forURLScheme: "orbe-test")
    let customWebView = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
    let customSpy = BrowserNavigationPolicySpy(target: isolatedRuntime)
    customWebView.navigationDelegate = customSpy
    defer {
      customWebView.stopLoading()
      customWebView.navigationDelegate = nil
      isolatedRuntime.invalidate()
    }

    let pageURL = URL(string: "orbe-test://host/index.html")!
    customSpy.overrideActionPolicy = { action in
      if !action.shouldPerformDownload, action.request.url == pageURL {
        return .allow
      }
      return nil
    }
    defer { customSpy.overrideActionPolicy = nil }

    customWebView.load(URLRequest(url: pageURL))
    pumpMain(
      until: { customSpy.commitCount >= 1 && customWebView.title == "CustomOrigin" },
      timeout: 6, "カスタムスキーム検証ページの読込完了")

    let countBefore = manager.items.count
    clickElement("custom-dl", in: customWebView)
    pumpMain(
      until: {
        customSpy.actionDecisions.contains {
          $0.url?.scheme == "orbe-test" && $0.url?.lastPathComponent == "secret.bin"
            && $0.shouldPerformDownload && $0.policy == .cancel
        }
      }, timeout: 5, "カスタムスキーム <a download> が shouldPerformDownload == true で .cancel される")
    nextTurn()
    XCTAssertEqual(manager.items.count, countBefore)
  }

  /// `file://` ページの表示不能ファイル（`navigationResponse` 経路）を本番 `decidePolicyFor` へ実到達させ、
  /// `allowedDownloadSchemes` 遮断が `.cancel` を返すことを守る。
  private func assertFileOriginDownloadBlockedBySchemeAllowlist(
    runtime: BrowserTabRuntime, spy: BrowserNavigationPolicySpy, manager: BrowserDownloadManager
  ) throws {
    let localDir = TestScratch.caseDir.appendingPathComponent("file-origin-dl", isDirectory: true)
    try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
    let binURL = localDir.appendingPathComponent("secret.orbeunknown")
    try Data([0x00, 0x01, 0x02, 0x03]).write(to: binURL)
    let pageURL = localDir.appendingPathComponent("index.html")
    let html = """
      <!doctype html><html><head><title>FileOrigin</title></head><body>
        <a id='bin-nav' href='secret.orbeunknown'>bin</a>
      </body></html>
      """
    try Data(html.utf8).write(to: pageURL)

    let normalizedPageURL = pageURL.resolvingSymlinksInPath().standardizedFileURL
    let normalizedBinURL = binURL.resolvingSymlinksInPath().standardizedFileURL
    var allowBinNavigation = false
    spy.overrideActionPolicy = { action in
      guard !action.shouldPerformDownload,
        let url = action.request.url?.resolvingSymlinksInPath().standardizedFileURL
      else { return nil }
      if url == normalizedPageURL { return .allow }
      if allowBinNavigation && url == normalizedBinURL { return .allow }
      return nil
    }
    defer { spy.overrideActionPolicy = nil }

    let commitsBefore = spy.commitCount
    runtime.webView.loadFileURL(pageURL, allowingReadAccessTo: localDir)
    pumpMain(
      until: {
        spy.commitCount > commitsBefore && !runtime.isLoading
          && runtime.webView.title == "FileOrigin"
      },
      timeout: 6, "file:// 検証ページの読込完了")

    let countBefore = manager.items.count
    // file:// の表示不能 MIME 応答: decidePolicyFor navigationResponse の allowedDownloadSchemes で .cancel。
    allowBinNavigation = true
    clickElement("bin-nav", in: runtime.webView)
    pumpMain(
      until: {
        spy.responseDecisions.contains {
          $0.url?.scheme == "file" && $0.url?.lastPathComponent == "secret.orbeunknown"
            && !$0.canShowMIMEType && $0.policy == .cancel
        }
      }, timeout: 5,
      "file:// の表示不能 MIME が decidePolicyFor navigationResponse で .cancel される")
    nextTurn()
    XCTAssertEqual(manager.items.count, countBefore)
  }
}

private final class CustomSchemeDownloadHandler: NSObject, WKURLSchemeHandler {
  private let pageHTML = """
    <!doctype html><html><head><title>CustomOrigin</title></head><body>
      <a id='custom-dl' href='orbe-test://host/secret.bin' download='secret.bin'>dl</a>
    </body></html>
    """

  func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
    let url = urlSchemeTask.request.url ?? URL(string: "orbe-test://host/index.html")!
    let isPage = url.path == "/index.html"
    let data = isPage ? Data(pageHTML.utf8) : Data("secret".utf8)
    let mimeType = isPage ? "text/html" : "application/octet-stream"
    let response = URLResponse(
      url: url, mimeType: mimeType, expectedContentLength: data.count,
      textEncodingName: isPage ? "utf-8" : nil)
    urlSchemeTask.didReceive(response)
    urlSchemeTask.didReceive(data)
    urlSchemeTask.didFinish()
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
