import Darwin
import Foundation
import XCTest

@testable import Orbe

/// `BrowserLivePortFilter`・`BrowserLiveEntry`・`BrowserLiveHTTPResponseParser`・
/// `LoopbackBrowserLiveHTTPProber`・`SystemBrowserLiveProcessScanner` の単体および実ループバック検証。
final class BrowserLiveCoreTests: OrbeTestCase {

  func testPortFilterClassifiesDualStackAndLoopbackAddresses() {
    let zeroV4 = in_addr(s_addr: 0)
    let loopbackV4 = makeIPv4("127.0.0.1")
    let customLoopbackV4 = makeIPv4("127.0.0.2")
    let lanV4 = makeIPv4("192.168.1.10")
    let zeroV6 = in6_addr()
    let loopbackV6 = makeIPv6("::1")
    let mappedAny = makeIPv6("::ffff:0.0.0.0")
    let mappedCustom = makeIPv6("::ffff:127.0.0.5")
    let mappedLan = makeIPv6("::ffff:10.0.0.1")
    let globalV6 = makeIPv6("2001:db8::1")

    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV4 | INI_IPV6), ipv4: zeroV4, ipv6: zeroV6),
      [.wildcard(.ipv6("::1")), .wildcard(.ipv4("127.0.0.1"))],
      "デュアルスタック :: は ::1 と 127.0.0.1 の双方を wildcard として返す")
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV6), ipv4: zeroV4, ipv6: zeroV6),
      [.wildcard(.ipv6("::1"))])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV6), ipv4: zeroV4, ipv6: loopbackV6),
      [.specific(.ipv6("::1"))])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV6), ipv4: zeroV4, ipv6: mappedAny),
      [.wildcard(.ipv4("127.0.0.1"))])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV6), ipv4: zeroV4, ipv6: mappedCustom),
      [.specific(.ipv4("127.0.0.5"))])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV6), ipv4: zeroV4, ipv6: mappedLan),
      [])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV6), ipv4: zeroV4, ipv6: globalV6),
      [])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET, vflag: UInt8(INI_IPV4), ipv4: zeroV4, ipv6: zeroV6),
      [.wildcard(.ipv4("127.0.0.1"))])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET, vflag: UInt8(INI_IPV4), ipv4: loopbackV4, ipv6: zeroV6),
      [.specific(.ipv4("127.0.0.1"))])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET, vflag: UInt8(INI_IPV4), ipv4: customLoopbackV4, ipv6: zeroV6),
      [.specific(.ipv4("127.0.0.2"))])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET, vflag: UInt8(INI_IPV4), ipv4: lanV4, ipv6: zeroV6),
      [])
  }

  func testPortFilterExcludedPortsAndDisplayLabels() {
    for port: UInt16 in [0, 22, 3306, 5432, 6379, 9222, 9229, 27017, 50051] {
      XCTAssertTrue(BrowserLivePortFilter.isExcludedPort(port), "\(port)")
    }
    for port: UInt16 in [80, 3000, 4000, 5173, 5174, 8000, 8080, 12345] {
      XCTAssertFalse(BrowserLivePortFilter.isExcludedPort(port), "\(port)")
    }
    XCTAssertEqual(
      BrowserLivePortFilter.displayHost(for: [.ipv4("127.0.0.2"), .ipv6("::1")]), "localhost")
    XCTAssertEqual(
      BrowserLivePortFilter.displayHost(for: [.ipv4("127.0.0.3"), .ipv4("127.0.0.2")]),
      "127.0.0.2")
    XCTAssertEqual(
      BrowserLivePortFilter.serverURL(displayHost: "localhost", port: 5174)?.absoluteString,
      "http://localhost:5174/")
    XCTAssertEqual(
      BrowserLivePortFilter.serverURL(displayHost: "127.0.0.2", port: 3000)?.absoluteString,
      "http://127.0.0.2:3000/")
  }

  func testEntryMatchesServerAndHandoffHost() throws {
    let standard = BrowserLiveEntry(
      id: UUID(), workspaceId: UUID(), worktreeRoot: "/tmp/repo-main",
      displayHost: "localhost", port: 5173,
      url: try XCTUnwrap(URL(string: "http://localhost:5173/")), state: .running)
    XCTAssertEqual(standard.handoffHost, "localhost")
    XCTAssertEqual(standard.hostPortLabel, "localhost:5173")
    XCTAssertEqual(standard.worktreeLabel, "repo-main")
    XCTAssertTrue(
      standard.matchesServer(url: try XCTUnwrap(URL(string: "http://localhost:5173/a"))))
    XCTAssertTrue(standard.matchesServer(url: try XCTUnwrap(URL(string: "http://127.0.0.1:5173/"))))
    XCTAssertTrue(standard.matchesServer(url: try XCTUnwrap(URL(string: "http://[::1]:5173/x"))))
    XCTAssertFalse(
      standard.matchesServer(url: try XCTUnwrap(URL(string: "https://localhost:5173/"))))
    XCTAssertFalse(
      standard.matchesServer(url: try XCTUnwrap(URL(string: "http://localhost:5174/"))))
    XCTAssertFalse(
      standard.matchesServer(url: try XCTUnwrap(URL(string: "http://127.0.0.2:5173/"))))

    let custom = BrowserLiveEntry(
      id: UUID(), workspaceId: UUID(), worktreeRoot: "/tmp/repo",
      displayHost: "127.0.0.2", port: 80,
      url: try XCTUnwrap(URL(string: "http://127.0.0.2:80/")), state: .running)
    XCTAssertTrue(custom.matchesServer(url: try XCTUnwrap(URL(string: "http://127.0.0.2/"))))
    XCTAssertFalse(custom.matchesServer(url: try XCTUnwrap(URL(string: "http://localhost/"))))
  }

  func testHTTPResponseParserClassifiesStatusesAndRedirects() {
    let ok = BrowserLiveHTTPResponseParser.parse(
      Array("HTTP/1.1 200 OK\r\nContent-Type: Text/HTML; charset=utf-8\r\n\r\n".utf8))
    if case .parsed(let resp) = ok {
      XCTAssertEqual(BrowserLiveHTTPResponseParser.classifyFinal(resp), .html(resolvedHost: nil))
      XCTAssertFalse(BrowserLiveHTTPResponseParser.shouldFallbackToGET(afterHead: resp))
    } else {
      return XCTFail("200 HTML の解析に失敗: \(ok)")
    }

    let apiNotFound = BrowserLiveHTTPResponseParser.ParsedResponse(
      statusCode: 404, contentTypeMediaType: "text/html", location: nil)
    XCTAssertEqual(BrowserLiveHTTPResponseParser.classifyFinal(apiNotFound), .nonHTML)
    for code in [200, 204, 401, 403, 500] {
      let resp = BrowserLiveHTTPResponseParser.ParsedResponse(
        statusCode: code, contentTypeMediaType: "application/xhtml+xml", location: nil)
      XCTAssertEqual(
        BrowserLiveHTTPResponseParser.classifyFinal(resp), .html(resolvedHost: nil), "\(code)")
    }
    for code in [101, 400, 404, 405, 426, 501, 502, 503] {
      let resp = BrowserLiveHTTPResponseParser.ParsedResponse(
        statusCode: code, contentTypeMediaType: "text/html", location: nil)
      XCTAssertEqual(BrowserLiveHTTPResponseParser.classifyFinal(resp), .nonHTML, "\(code)")
    }
    XCTAssertEqual(
      BrowserLiveHTTPResponseParser.parse(Array("SSH-2.0-OpenSSH\r\n".utf8)), .nonHTTP)
    XCTAssertEqual(
      BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: "/app?tab=1#top", currentPath: "/", displayHost: "localhost", port: 3000),
      "/app?tab=1")
    XCTAssertEqual(
      BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: "http://127.0.0.1:3000/login", currentPath: "/",
        displayHost: "localhost", port: 3000),
      "/login")
    XCTAssertNil(
      BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: "https://localhost:3000/login", currentPath: "/",
        displayHost: "localhost", port: 3000))
    XCTAssertNil(
      BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: "//evil.example/x", currentPath: "/", displayHost: "localhost", port: 3000))
    XCTAssertNil(
      BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: "/bad\r\nInjected: 1", currentPath: "/", displayHost: "localhost", port: 3000))
  }

  func testHTTPProberHandlesHeadHostFallbackRedirectsAndNonLoopback() throws {
    let recordedLock = NSLock()
    var recordedRequests: [String] = []
    let listener = try LoopbackListener(label: "test.browser.live.prober")
    defer { listener.stop() }
    listener.start { fd in
      defer { Darwin.close(fd) }
      var buf = [UInt8](repeating: 0, count: 2048)
      let n = Darwin.recv(fd, &buf, buf.count, 0)
      guard n > 0, let req = String(bytes: buf[0..<n], encoding: .utf8) else { return }
      recordedLock.withLock { recordedRequests.append(req) }
      let response: String
      if req.hasPrefix("HEAD / ") {
        response = "HTTP/1.1 302 Found\r\nLocation: /app\r\nConnection: close\r\n\r\n"
      } else if req.hasPrefix("HEAD /app ") {
        response = "HTTP/1.1 405 Method Not Allowed\r\nConnection: close\r\n\r\n"
      } else if req.hasPrefix("GET /app ") {
        response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<h1>hi</h1>"
      } else {
        response = "HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\n\r\n"
      }
      _ = response.utf8CString.withUnsafeBufferPointer { ptr in
        Darwin.send(fd, ptr.baseAddress, response.utf8.count, 0)
      }
    }

    let prober = LoopbackBrowserLiveHTTPProber(timeoutMs: 400)
    XCTAssertEqual(
      prober.probe(addresses: [.ipv4("93.184.216.34")], displayHost: "localhost", port: 80),
      .nonHTML, "ループバック外アドレスは接続せず拒否")
    XCTAssertEqual(
      prober.probe(
        addresses: [.ipv4("127.0.0.1")], displayHost: "localhost", port: listener.port),
      .html(resolvedHost: nil))
    let captured = recordedLock.withLock { recordedRequests }
    XCTAssertEqual(captured.count, 3, "HEAD / → 302 → HEAD /app (405) → GET /app (200 HTML)")
    XCTAssertTrue(
      captured.allSatisfy { $0.contains("Host: localhost:\(listener.port)\r\n") },
      "標準ループバックでは Host: localhost:<port> を送る")
  }

  func testProcessScannerDetectsSelfListenerAndCollapsesWorkers() throws {
    let listener = try LoopbackListener(label: "test.browser.live.scanner")
    defer { listener.stop() }
    listener.start { Darwin.close($0) }

    let currentRoot = GitWorktreeRoot.root(of: FileManager.default.currentDirectoryPath)
    let excludingSelf = SystemBrowserLiveProcessScanner(excludeSelfPID: true)
    XCTAssertFalse(
      excludingSelf.scan(watchedRoots: [currentRoot]).contains { $0.port == listener.port })

    let includingSelf = SystemBrowserLiveProcessScanner(excludeSelfPID: false)
    let found = includingSelf.scan(watchedRoots: [currentRoot])
    let match = try XCTUnwrap(found.first { $0.port == listener.port })
    XCTAssertEqual(match.identity.pid, getpid())
    XCTAssertEqual(match.displayHost, "localhost")
    XCTAssertEqual(match.probeAddresses, [.ipv4("127.0.0.1")])

    let key = BrowserLiveObservedKey(worktreeRoot: "/repo", baseHost: "localhost", port: 3000)
    let workerA = BrowserLiveListeningSocket(
      worktreeRoot: "/repo", displayHost: "localhost", port: 3000,
      identity: BrowserLiveProcessIdentity(pid: 200, startSec: 1, startUsec: 0),
      probeAddresses: [.ipv4("127.0.0.1")])
    let workerB = BrowserLiveListeningSocket(
      worktreeRoot: "/repo", displayHost: "localhost", port: 3000,
      identity: BrowserLiveProcessIdentity(pid: 150, startSec: 1, startUsec: 0),
      probeAddresses: [.ipv6("::1")])
    let collapsedDefault = SystemBrowserLiveProcessScanner.collapseWorkers(
      [workerA, workerB], preferredPIDsByKey: [:])
    XCTAssertEqual(collapsedDefault.first?.identity.pid, 150)
    XCTAssertEqual(collapsedDefault.first?.probeAddresses, [.ipv6("::1"), .ipv4("127.0.0.1")])

    let collapsedPreferred = SystemBrowserLiveProcessScanner.collapseWorkers(
      [workerA, workerB], preferredPIDsByKey: [key: 200])
    XCTAssertEqual(collapsedPreferred.first?.identity.pid, 200)
  }

  func makeIPv4(_ raw: String) -> in_addr {
    var addr = in_addr()
    _ = raw.withCString { inet_pton(AF_INET, $0, &addr) }
    return addr
  }

  func makeIPv6(_ raw: String) -> in6_addr {
    var addr = in6_addr()
    _ = raw.withCString { inet_pton(AF_INET6, $0, &addr) }
    return addr
  }
}

extension BrowserLiveCoreTests {
  /// `HEAD` の `Content-Type` 欠落時 `GET` 1 回フォールバック、同一オリジン 3xx の 2 ホップ上限、
  /// 接続拒否・ヘッダ完結前切断の `.retryable`、および `.nonHTML` と `.retryable` 混在時の最終分類を守る。
  func testHTTPProberHandlesMissingContentTypeFallbackRedirectHopCapAndRetryable() throws {
    let prober = LoopbackBrowserLiveHTTPProber(timeoutMs: 400)
    try assertMissingContentTypeFallsBackToGET(prober: prober)
    try assertRedirectExceedingTwoHopsReturnsNonHTML(prober: prober)
    try assertRefusedTruncatedAndMixedAddressesClassifyRetryableVsNonHTML(prober: prober)
  }

  private func assertMissingContentTypeFallsBackToGET(
    prober: LoopbackBrowserLiveHTTPProber
  ) throws {
    let lock = NSLock()
    var methods: [String] = []
    let listener = try LoopbackListener(label: "test.browser.live.prober.ct")
    defer { listener.stop() }
    listener.start { fd in
      defer { Darwin.close(fd) }
      var buf = [UInt8](repeating: 0, count: 1024)
      let n = Darwin.recv(fd, &buf, buf.count, 0)
      guard n > 0, let req = String(bytes: buf[0..<n], encoding: .utf8) else { return }
      let method = req.split(separator: " ").first.map(String.init) ?? ""
      lock.withLock { methods.append(method) }
      let response =
        method == "HEAD"
        ? "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n"
        : "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nConnection: close\r\n\r\n<p>ok</p>"
      _ = response.utf8CString.withUnsafeBufferPointer { ptr in
        Darwin.send(fd, ptr.baseAddress, response.utf8.count, 0)
      }
    }
    XCTAssertEqual(
      prober.probe(
        addresses: [.ipv4("127.0.0.1")], displayHost: "localhost", port: listener.port),
      .html(resolvedHost: nil), "HEAD 200 で Content-Type 欠落時は GET へフォールバックして HTML を受理する")
    XCTAssertEqual(lock.withLock { methods }, ["HEAD", "GET"])
  }

  private func assertRedirectExceedingTwoHopsReturnsNonHTML(
    prober: LoopbackBrowserLiveHTTPProber
  ) throws {
    let lock = NSLock()
    var paths: [String] = []
    let listener = try LoopbackListener(label: "test.browser.live.prober.hops")
    defer { listener.stop() }
    listener.start { fd in
      defer { Darwin.close(fd) }
      var buf = [UInt8](repeating: 0, count: 1024)
      let n = Darwin.recv(fd, &buf, buf.count, 0)
      guard n > 0, let req = String(bytes: buf[0..<n], encoding: .utf8) else { return }
      let path = req.split(separator: " ").dropFirst().first.map(String.init) ?? ""
      lock.withLock { paths.append(path) }
      let response: String
      switch path {
      case "/": response = "HTTP/1.1 302 Found\r\nLocation: /h1\r\n\r\n"
      case "/h1": response = "HTTP/1.1 302 Found\r\nLocation: /h2\r\n\r\n"
      case "/h2": response = "HTTP/1.1 302 Found\r\nLocation: /h3\r\n\r\n"
      default: response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n"
      }
      _ = response.utf8CString.withUnsafeBufferPointer { ptr in
        Darwin.send(fd, ptr.baseAddress, response.utf8.count, 0)
      }
    }
    XCTAssertEqual(
      prober.probe(
        addresses: [.ipv4("127.0.0.1")], displayHost: "localhost", port: listener.port),
      .nonHTML, "同一オリジン 3xx が 2 ホップを超えたら追跡を打ち切って .nonHTML を返す")
    XCTAssertEqual(lock.withLock { paths }, ["/", "/h1", "/h2"])
  }

  private func assertRefusedTruncatedAndMixedAddressesClassifyRetryableVsNonHTML(
    prober: LoopbackBrowserLiveHTTPProber
  ) throws {
    let closedPort = try LocalLoopbackHTTPServer.reserveClosedPort()
    XCTAssertEqual(
      prober.probe(addresses: [.ipv4("127.0.0.1")], displayHost: "localhost", port: closedPort),
      .retryable, "未待ち受けポートへの接続拒否は .retryable を返す")

    let eofListener = try LoopbackListener(label: "test.browser.live.prober.eof")
    defer { eofListener.stop() }
    eofListener.start { fd in
      defer { Darwin.close(fd) }
      var reqBuf = [UInt8](repeating: 0, count: 1024)
      _ = Darwin.recv(fd, &reqBuf, reqBuf.count, 0)
      let partial = "HTTP/1.1 200 OK\r\nContent-Type: text/html"
      _ = partial.utf8CString.withUnsafeBufferPointer { ptr in
        Darwin.send(fd, ptr.baseAddress, partial.utf8.count, 0)
      }
      _ = Darwin.shutdown(fd, SHUT_WR)
    }
    XCTAssertEqual(
      prober.probe(
        addresses: [.ipv4("127.0.0.1")], displayHost: "localhost", port: eofListener.port),
      .retryable, "ヘッダ終端到達前の切断は .retryable を返す")

    let jsonListener = try LoopbackListener(label: "test.browser.live.prober.json")
    defer { jsonListener.stop() }
    jsonListener.start { fd in
      defer { Darwin.close(fd) }
      var buf = [UInt8](repeating: 0, count: 1024)
      _ = Darwin.recv(fd, &buf, buf.count, 0)
      let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{}"
      _ = resp.utf8CString.withUnsafeBufferPointer { ptr in
        Darwin.send(fd, ptr.baseAddress, resp.utf8.count, 0)
      }
    }
    XCTAssertEqual(
      prober.probe(
        addresses: [.ipv4("127.0.0.1"), .ipv6("::1")],
        displayHost: "localhost", port: jsonListener.port),
      .nonHTML, "1 件目が .nonHTML で後続が接続不能 (.retryable) のときは .nonHTML へ落ち着く")
  }
}
