import Darwin
import Foundation
import XCTest

@testable import Orbe

/// 同一ポート上の IPv6 / IPv4 片側占有（ポートシャドウイング）解決・IPv6 リテラル表現・複数アドレスプローブの回帰検証。
extension BrowserLiveCoreTests {

  func testPortShadowingResolvesIPv4AndIPv6FallbacksAndExcludesFullyShadowed() throws {
    let dualStack: [BrowserLiveSocketBinding] = [
      .wildcard(.ipv6("::1")), .wildcard(.ipv4("127.0.0.1")),
    ]

    // 別 PID が特定 [::1]:5174 を占有中に自 worktree が dual-stack :: を開いた場合 → 127.0.0.1 へ確定。
    var ownV6 = BrowserLivePortOwnership()
    ownV6.record(pid: 900, bindings: [.specific(.ipv6("::1"))])
    let ipv4Resolved = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [makeObserved(root: "/repo-b", port: 5174, pid: 500, bindings: dualStack)],
      ownershipByPort: [5174: ownV6])
    let ipv4Match = try XCTUnwrap(ipv4Resolved.first)
    XCTAssertEqual(ipv4Resolved.count, 1)
    XCTAssertEqual(ipv4Match.probeAddresses, [.ipv4("127.0.0.1")])
    XCTAssertEqual(ipv4Match.displayHost, "127.0.0.1")
    XCTAssertEqual(
      BrowserLivePortFilter.serverURL(displayHost: ipv4Match.displayHost, port: ipv4Match.port)?
        .absoluteString,
      "http://127.0.0.1:5174/")

    // 逆方向: 別 PID が特定 127.0.0.1:5174 を占有中に dual-stack :: を開いた場合 → ::1 へ確定。
    var ownV4 = BrowserLivePortOwnership()
    ownV4.record(pid: 901, bindings: [.specific(.ipv4("127.0.0.1"))])
    let ipv6Resolved = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [makeObserved(root: "/repo-b", port: 5174, pid: 501, bindings: dualStack)],
      ownershipByPort: [5174: ownV4])
    let ipv6Match = try XCTUnwrap(ipv6Resolved.first)
    XCTAssertEqual(ipv6Match.probeAddresses, [.ipv6("::1")])
    XCTAssertEqual(ipv6Match.displayHost, "::1")
    XCTAssertEqual(
      BrowserLivePortFilter.serverURL(displayHost: ipv6Match.displayHost, port: ipv6Match.port)?
        .absoluteString,
      "http://[::1]:5174/")

    // ワイルドカード単独バインドが特定バインドで完全に隠蔽される場合は候補から除外。
    let fullyShadowedV6 = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [makeObserved(root: "/repo-b", port: 5174, pid: 502, bindings: [.wildcard(.ipv6("::1"))])],
      ownershipByPort: [5174: ownV6])
    XCTAssertTrue(fullyShadowedV6.isEmpty)

    // 競合なしなら従来どおり "localhost" を維持。
    let clean = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [makeObserved(root: "/repo-b", port: 5175, pid: 503, bindings: dualStack)],
      ownershipByPort: [:])
    XCTAssertEqual(clean.first?.displayHost, "localhost")
    XCTAssertEqual(clean.first?.probeAddresses, [.ipv6("::1"), .ipv4("127.0.0.1")])
  }

  func testPortShadowingHandlesMultiWorkersOppositeWildcardsAndCompetingWorktrees() throws {
    // 同一 worktree のマルチワーカー（::1 と 127.0.0.1）は互いに競合とみなさず "localhost" 維持。
    let workerV6 = makeObserved(
      root: "/repo", port: 3000, pid: 150, bindings: [.specific(.ipv6("::1"))])
    let workerV4 = makeObserved(
      root: "/repo", port: 3000, pid: 200, bindings: [.specific(.ipv4("127.0.0.1"))])
    let sameGroup = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [workerV4, workerV6], ownershipByPort: [:])
    XCTAssertEqual(sameGroup.count, 1)
    XCTAssertEqual(sameGroup.first?.displayHost, "localhost")
    XCTAssertEqual(sameGroup.first?.probeAddresses, [.ipv6("::1"), .ipv4("127.0.0.1")])

    // 2 つの監視対象 worktree が同一ポート 5174 で特定 ::1 と dual-stack :: に分かれる場合。
    let repoA = makeObserved(
      root: "/repo-a", port: 5174, pid: 100, bindings: [.specific(.ipv6("::1"))])
    let repoB = makeObserved(
      root: "/repo-b", port: 5174, pid: 200,
      bindings: [.wildcard(.ipv6("::1")), .wildcard(.ipv4("127.0.0.1"))])
    let competing = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [repoA, repoB], ownershipByPort: [:])
    XCTAssertEqual(competing.count, 2)
    let matchA = try XCTUnwrap(competing.first { $0.worktreeRoot == "/repo-a" })
    let matchB = try XCTUnwrap(competing.first { $0.worktreeRoot == "/repo-b" })
    XCTAssertEqual(matchA.displayHost, "::1")
    XCTAssertEqual(matchA.probeAddresses, [.ipv6("::1")])
    XCTAssertEqual(matchB.displayHost, "127.0.0.1")
    XCTAssertEqual(matchB.probeAddresses, [.ipv4("127.0.0.1")])

    // 別 PID が反対ファミリのワイルドカード（:: v6-only）を持つ場合も特定 127.0.0.1 は "127.0.0.1" へ回避し、
    // 同一 (worktreeRoot, baseHost, port) キーの preferredPIDsByKey を引き継ぐ。
    var ownWildcardV6 = BrowserLivePortOwnership()
    ownWildcardV6.record(pid: 999, bindings: [.wildcard(.ipv6("::1"))])
    let preferredKey = BrowserLiveObservedKey(
      worktreeRoot: "/repo-c", baseHost: "localhost", port: 5176)
    let specificV4 = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [
        makeObserved(
          root: "/repo-c", port: 5176, pid: 300, bindings: [.specific(.ipv4("127.0.0.1"))]),
        makeObserved(
          root: "/repo-c", port: 5176, pid: 310, bindings: [.specific(.ipv4("127.0.0.1"))]),
      ],
      ownershipByPort: [5176: ownWildcardV6],
      preferredPIDsByKey: [preferredKey: 310])
    XCTAssertEqual(specificV4.first?.displayHost, "127.0.0.1")
    XCTAssertEqual(specificV4.first?.identity.pid, 310)
    XCTAssertEqual(specificV4.first?.probeAddresses, [.ipv4("127.0.0.1")])
  }

  func testIPv6AndIPv4LiteralURLHostLabelMatchingAndRedirects() throws {
    XCTAssertEqual(
      BrowserLivePortFilter.serverURL(displayHost: "::1", port: 5174)?.absoluteString,
      "http://[::1]:5174/")
    XCTAssertEqual(
      BrowserLivePortFilter.serverURL(displayHost: "[::1]", port: 5174)?.absoluteString,
      "http://[::1]:5174/")
    XCTAssertEqual(
      BrowserLivePortFilter.serverURL(displayHost: "127.0.0.1", port: 5174)?.absoluteString,
      "http://127.0.0.1:5174/")
    XCTAssertEqual(
      BrowserLivePortFilter.hostPortLabel(displayHost: "::1", port: 5174), "[::1]:5174")
    XCTAssertEqual(
      BrowserLivePortFilter.hostPortLabel(displayHost: "[::1]", port: 5174), "[::1]:5174")
    XCTAssertEqual(
      BrowserLivePortFilter.hostPortLabel(displayHost: "127.0.0.1", port: 5174), "127.0.0.1:5174")

    XCTAssertTrue(BrowserLivePortFilter.matchesDisplayHost("::1", displayHost: "::1"))
    XCTAssertTrue(BrowserLivePortFilter.matchesDisplayHost("[::1]", displayHost: "::1"))
    XCTAssertTrue(BrowserLivePortFilter.matchesDisplayHost("::1", displayHost: "[::1]"))
    XCTAssertFalse(BrowserLivePortFilter.matchesDisplayHost("localhost", displayHost: "::1"))
    XCTAssertFalse(BrowserLivePortFilter.matchesDisplayHost("127.0.0.1", displayHost: "::1"))
    XCTAssertTrue(BrowserLivePortFilter.matchesDisplayHost("127.0.0.1", displayHost: "127.0.0.1"))
    XCTAssertFalse(BrowserLivePortFilter.matchesDisplayHost("localhost", displayHost: "127.0.0.1"))
    XCTAssertFalse(BrowserLivePortFilter.matchesDisplayHost("::1", displayHost: "127.0.0.1"))

    let ipv6URL = try XCTUnwrap(BrowserLivePortFilter.serverURL(displayHost: "::1", port: 5174))
    let ipv6Entry = BrowserLiveEntry(
      id: UUID(), workspaceId: UUID(), worktreeRoot: "/tmp/repo",
      displayHost: "::1", port: 5174, url: ipv6URL, state: .running)
    XCTAssertEqual(ipv6Entry.handoffHost, "::1")
    XCTAssertEqual(ipv6Entry.hostPortLabel, "[::1]:5174")
    XCTAssertTrue(
      ipv6Entry.matchesServer(url: try XCTUnwrap(URL(string: "http://[::1]:5174/app"))))
    XCTAssertFalse(
      ipv6Entry.matchesServer(url: try XCTUnwrap(URL(string: "http://127.0.0.1:5174/"))))
    XCTAssertFalse(
      ipv6Entry.matchesServer(url: try XCTUnwrap(URL(string: "http://localhost:5174/"))))
    XCTAssertFalse(
      ipv6Entry.matchesServer(url: try XCTUnwrap(URL(string: "http://127.0.0.2:5174/"))))

    XCTAssertEqual(
      BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: "http://[::1]:5174/login", currentPath: "/", displayHost: "::1", port: 5174),
      "/login")
    XCTAssertEqual(
      BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: "app", currentPath: "/", displayHost: "::1", port: 5174),
      "/app")
    XCTAssertNil(
      BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: "http://127.0.0.1:5174/login", currentPath: "/", displayHost: "::1", port: 5174))
  }

  func testHTTPProberContinuesAfterNonHTMLAddressAndFormatsIPv6HostHeader() throws {
    let (v4Listener, v6Listener) = try makePairedLoopbackListeners()
    defer {
      v4Listener.stop()
      v6Listener.stop()
    }
    let lock = NSLock()
    var v6Hits = 0
    var v4Hits = 0

    v6Listener.start { fd in
      defer { Darwin.close(fd) }
      _ = Self.readRequest(from: fd)
      lock.withLock { v6Hits += 1 }
      Self.sendResponse("HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\n\r\n", to: fd)
    }
    v4Listener.start { fd in
      defer { Darwin.close(fd) }
      _ = Self.readRequest(from: fd)
      lock.withLock { v4Hits += 1 }
      Self.sendResponse("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n", to: fd)
    }

    let prober = LoopbackBrowserLiveHTTPProber(timeoutMs: 400)
    XCTAssertEqual(
      prober.probe(
        addresses: [.ipv6("::1"), .ipv4("127.0.0.1")],
        displayHost: "localhost",
        port: v4Listener.port),
      .html(resolvedHost: "127.0.0.1"),
      "先頭 [::1] が 404 (.nonHTML) でも後続 127.0.0.1 の 200 HTML で実到達ホスト付き .html を返す")
    XCTAssertEqual(lock.withLock { v6Hits }, 1)
    XCTAssertEqual(lock.withLock { v4Hits }, 1)
    XCTAssertEqual(
      prober.probe(addresses: [.ipv6("::1")], displayHost: "::1", port: v6Listener.port),
      .nonHTML)

    let v6HTML = try IPv6LoopbackListener(label: "test.browser.live.prober.v6", port: 0)
    defer { v6HTML.stop() }
    var v6Requests: [String] = []
    v6HTML.start { fd in
      defer { Darwin.close(fd) }
      guard let req = Self.readRequest(from: fd) else { return }
      lock.withLock { v6Requests.append(req) }
      if req.hasPrefix("HEAD / ") {
        Self.sendResponse(
          "HTTP/1.1 302 Found\r\nLocation: app\r\nConnection: close\r\n\r\n", to: fd)
      } else {
        Self.sendResponse("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n", to: fd)
      }
    }
    XCTAssertEqual(
      prober.probe(addresses: [.ipv6("::1")], displayHost: "::1", port: v6HTML.port),
      .html(resolvedHost: nil))
    let capturedV6 = lock.withLock { v6Requests }
    XCTAssertEqual(capturedV6.count, 2)
    XCTAssertTrue(
      capturedV6.allSatisfy { $0.contains("Host: [::1]:\(v6HTML.port)\r\n") },
      "IPv6 リテラルでは Host: [::1]:<port> を送る")
  }

  private func makeObserved(
    root: String,
    port: UInt16,
    pid: pid_t,
    bindings: [BrowserLiveSocketBinding]
  ) -> SystemBrowserLiveProcessScanner.ObservedPortBindings {
    SystemBrowserLiveProcessScanner.ObservedPortBindings(
      worktreeRoot: root,
      port: port,
      identity: BrowserLiveProcessIdentity(pid: pid, startSec: 1, startUsec: 0),
      bindings: bindings)
  }

  private func makePairedLoopbackListeners() throws -> (LoopbackListener, IPv6LoopbackListener) {
    for _ in 0..<8 {
      let v4 = try LoopbackListener(label: "test.browser.live.pair.v4", port: 0)
      do {
        let v6 = try IPv6LoopbackListener(label: "test.browser.live.pair.v6", port: v4.port)
        return (v4, v6)
      } catch {
        v4.stop()
      }
    }
    throw POSIXError(.EADDRINUSE)
  }

  private static func readRequest(from fd: Int32) -> String? {
    var buf = [UInt8](repeating: 0, count: 2048)
    let n = Darwin.recv(fd, &buf, buf.count, 0)
    guard n > 0 else { return nil }
    return String(bytes: buf[0..<n], encoding: .utf8)
  }

  private static func sendResponse(_ response: String, to fd: Int32) {
    _ = response.utf8CString.withUnsafeBufferPointer { ptr in
      Darwin.send(fd, ptr.baseAddress, response.utf8.count, 0)
    }
  }
}

/// `[::1]` 専用のテスト用リスナー（`IPV6_V6ONLY` で同一ポートの `127.0.0.1` と独立共存させる）。
private final class IPv6LoopbackListener: @unchecked Sendable {
  private let queue: DispatchQueue
  private var listenFD: Int32
  private var acceptSource: DispatchSourceRead?
  private var onAccept: ((Int32) -> Void)?
  private let closeDone = DispatchSemaphore(value: 0)
  let port: UInt16

  init(label: String, port: UInt16) throws {
    let (fd, boundPort) = try Self.bindIPv6Loopback(port: port)
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      Darwin.close(fd)
      throw POSIXError(.EIO)
    }
    self.queue = DispatchQueue(label: label)
    self.listenFD = fd
    self.port = boundPort

    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    let done = closeDone
    source.setEventHandler { [weak self] in self?.acceptAvailable() }
    source.setCancelHandler {
      Darwin.close(fd)
      done.signal()
    }
    self.acceptSource = source
  }

  func start(onAccept: @escaping (Int32) -> Void) {
    queue.sync {
      guard let source = acceptSource, self.onAccept == nil else { return }
      self.onAccept = onAccept
      source.resume()
    }
  }

  deinit {
    if let source = acceptSource {
      if onAccept == nil { source.resume() }
      source.cancel()
    }
  }

  func stop() {
    let cancelled: Bool = queue.sync {
      guard let source = acceptSource else { return false }
      let needsResume = onAccept == nil
      acceptSource = nil
      onAccept = nil
      listenFD = -1
      if needsResume { source.resume() }
      source.cancel()
      return true
    }
    if cancelled {
      closeDone.wait()
    }
  }

  private func acceptAvailable() {
    guard listenFD >= 0, let onAccept else { return }
    while true {
      let client = accept(listenFD, nil, nil)
      if client < 0 { break }
      let flags = fcntl(client, F_GETFL)
      if flags >= 0 { _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK) }
      var noSigPipe: Int32 = 1
      _ = setsockopt(
        client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
      var tv = timeval(tv_sec: 2, tv_usec: 0)
      _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
      onAccept(client)
    }
  }

  private static func bindIPv6Loopback(port: UInt16) throws -> (Int32, UInt16) {
    let fd = socket(AF_INET6, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var yes: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    _ = setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &yes, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in6()
    addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    addr.sin6_family = sa_family_t(AF_INET6)
    addr.sin6_port = port.bigEndian
    addr.sin6_addr = in6addr_loopback

    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
    guard bound == 0, listen(fd, 16) == 0 else {
      Darwin.close(fd)
      throw POSIXError(.EADDRINUSE)
    }

    var actual = sockaddr_in6()
    var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
    _ = withUnsafeMutablePointer(to: &actual) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(fd, $0, &len)
      }
    }
    return (fd, UInt16(bigEndian: actual.sin6_port))
  }
}
