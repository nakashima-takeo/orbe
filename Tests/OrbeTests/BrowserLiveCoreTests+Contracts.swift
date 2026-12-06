import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// XNU IPv4 射影 `AF_INET6` 分類・ソケットプローブのタイムアウト／ヘッダ上限・
/// `worktreeLabel` フォールバック無害化・汎用監視ルート除外を守る。
extension BrowserLiveCoreTests {
  func testPortFilterClassifiesXNUIPv4MappedIPv6SocketAndDetectsRealBind() throws {
    let zeroV4 = in_addr(s_addr: 0)
    let loopbackV4 = makeIPv4("127.0.0.1")
    let lanV4 = makeIPv4("192.168.1.10")
    let zeroV6 = in6_addr()
    let loopbackV6 = makeIPv6("::1")

    // XNU の AF_INET6 デュアルスタックで ::ffff:127.0.0.1 / ::ffff:0.0.0.0 を bind すると
    // soi_family == AF_INET6 かつ insi_vflag == INI_IPV4（ina_6 先頭 12 バイト 0）になる。
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV4), ipv4: loopbackV4, ipv6: zeroV6),
      [.specific(.ipv4("127.0.0.1"))],
      "AF_INET6 + INI_IPV4 の 127.0.0.1 は IPv4 特定バインドとして分類する")
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV4), ipv4: zeroV4, ipv6: zeroV6),
      [.wildcard(.ipv4("127.0.0.1"))],
      "AF_INET6 + INI_IPV4 の 0.0.0.0 は ::1 を含めず IPv4 wildcard のみ返す")
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: UInt8(INI_IPV4), ipv4: lanV4, ipv6: zeroV6),
      [])
    // vflag == 0 のときのみ family へフォールバックする。
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET6, vflag: 0, ipv4: zeroV4, ipv6: loopbackV6),
      [.specific(.ipv6("::1"))])
    XCTAssertEqual(
      BrowserLivePortFilter.classifySocket(
        family: AF_INET, vflag: 0, ipv4: loopbackV4, ipv6: zeroV6),
      [.specific(.ipv4("127.0.0.1"))])

    // 実カーネル疎通: AF_INET6 + IPV6_V6ONLY = 0 で ::ffff:127.0.0.1 に bind し proc_pidfdinfo で検知する。
    let (fd, port) = try bindIPv4MappedIPv6Loopback()
    defer { Darwin.close(fd) }
    let currentRoot = GitWorktreeRoot.root(of: FileManager.default.currentDirectoryPath)
    let scanner = SystemBrowserLiveProcessScanner(excludeSelfPID: false)
    let match = try XCTUnwrap(
      scanner.scan(watchedRoots: [currentRoot]).first { $0.port == port },
      "実 AF_INET6 デュアルスタック ::ffff:127.0.0.1 リスナーを検知できる")
    XCTAssertEqual(match.probeAddresses, [.ipv4("127.0.0.1")])
    XCTAssertEqual(match.displayHost, "localhost")
  }

  func testHTTPProberEnforcesTimeoutAndMaxHeaderBytesLimit() throws {
    let hanging = try HangingLoopbackServer()
    defer { hanging.stop() }
    let shortProber = LoopbackBrowserLiveHTTPProber(timeoutMs: 50)
    XCTAssertEqual(
      shortProber.probe(
        addresses: [.ipv4("127.0.0.1")], displayHost: "localhost", port: hanging.port),
      .retryable, "応答を返さないサーバーは全体タイムアウトで .retryable を返す")
    pumpMain(
      until: { hanging.acceptedCount >= 1 },
      timeout: 5, "HangingLoopbackServer がプローブ接続を受理している")
    XCTAssertEqual(hanging.acceptedCount, 1)

    let oversizeListener = try LoopbackListener(label: "test.browser.live.prober.oversize")
    defer { oversizeListener.stop() }
    oversizeListener.start { fd in
      defer { Darwin.close(fd) }
      var reqBuf = [UInt8](repeating: 0, count: 1024)
      _ = Darwin.recv(fd, &reqBuf, reqBuf.count, 0)
      let payload = Array(
        ("HTTP/1.1 200 OK\r\nX-Pad: "
          + String(repeating: "a", count: LoopbackBrowserLiveHTTPProber.maxHeaderBytes + 512))
          .utf8)
      var sent = 0
      while sent < payload.count {
        let written = payload.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return -1 }
          return Darwin.send(fd, base.advanced(by: sent), payload.count - sent, 0)
        }
        if written <= 0 { break }
        sent += written
      }
      _ = Darwin.shutdown(fd, SHUT_WR)
    }
    let prober = LoopbackBrowserLiveHTTPProber(timeoutMs: 400)
    XCTAssertEqual(
      prober.probe(
        addresses: [.ipv4("127.0.0.1")], displayHost: "localhost", port: oversizeListener.port),
      .nonHTML, "8KB 超でヘッダ終端に到達しない応答は打ち切って .nonHTML を返す")
  }

  func testWorktreeLabelSanitizesAndTruncatesFallbackPath() {
    let dirtyParent = "/tmp/\u{202E}proj\u{0007}/" + String(repeating: "x", count: 320)
    let dirtyLeaf = "\u{202E}\u{2066}\u{0007}\u{001B}   "
    let label = BrowserLivePortFilter.worktreeLabel(for: "\(dirtyParent)/\(dirtyLeaf)")
    XCTAssertFalse(label.isEmpty)
    XCTAssertFalse(label.unicodeScalars.contains(where: \.properties.isBidiControl))
    XCTAssertFalse(
      label.unicodeScalars.contains { $0.properties.generalCategory == .control })
    XCTAssertLessThanOrEqual(label.unicodeScalars.count, BrowserTabDisplay.maxTitleLength)
    XCTAssertEqual(label.unicodeScalars.count, BrowserTabDisplay.maxTitleLength)
    XCTAssertTrue(label.hasPrefix("/tmp/proj/"))
    XCTAssertEqual(BrowserLivePortFilter.worktreeLabel(for: "/"), "/")
  }

  func testIsEligibleWorktreeRootExcludesEmptyRootAndCanonicalHome() throws {
    let fakeHome = TestScratch.caseDir.appendingPathComponent("fake-home", isDirectory: true)
    let subProject = fakeHome.appendingPathComponent("app", isDirectory: true)
    let siblingRepo = TestScratch.caseDir.appendingPathComponent("repo-a", isDirectory: true)
    let homeSymlink = TestScratch.caseDir.appendingPathComponent("home-link")
    try FileManager.default.createDirectory(at: subProject, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: siblingRepo, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: homeSymlink, withDestinationURL: fakeHome)

    XCTAssertFalse(
      BrowserLivePortFilter.isEligibleWorktreeRoot("", homeDirectory: fakeHome.path))
    XCTAssertFalse(
      BrowserLivePortFilter.isEligibleWorktreeRoot("/", homeDirectory: fakeHome.path))
    XCTAssertFalse(
      BrowserLivePortFilter.isEligibleWorktreeRoot(fakeHome.path, homeDirectory: fakeHome.path))
    XCTAssertFalse(
      BrowserLivePortFilter.isEligibleWorktreeRoot(
        fakeHome.path + "/", homeDirectory: fakeHome.path))
    XCTAssertFalse(
      BrowserLivePortFilter.isEligibleWorktreeRoot(
        homeSymlink.path, homeDirectory: fakeHome.path),
      "シンボリックリンク経由でホームディレクトリと一致するルートも除外する")
    XCTAssertTrue(
      BrowserLivePortFilter.isEligibleWorktreeRoot(subProject.path, homeDirectory: fakeHome.path))
    XCTAssertTrue(
      BrowserLivePortFilter.isEligibleWorktreeRoot(siblingRepo.path, homeDirectory: fakeHome.path))
  }

  func testNonStandardLoopbackBaseHostSeparatesObservedSockets() throws {
    XCTAssertEqual(BrowserLivePortFilter.baseHost(for: "localhost"), "localhost")
    XCTAssertEqual(BrowserLivePortFilter.baseHost(for: "127.0.0.1"), "localhost")
    XCTAssertEqual(BrowserLivePortFilter.baseHost(for: "::1"), "localhost")
    XCTAssertEqual(BrowserLivePortFilter.baseHost(for: "[::1]"), "localhost")
    XCTAssertEqual(BrowserLivePortFilter.baseHost(for: "127.0.0.2"), "127.0.0.2")

    // 同一 worktree・同ポートで別 PID が 127.0.0.1 と 127.0.0.2 を並立しても別キーへ分離される。
    let pid1 = BrowserLiveProcessIdentity(pid: 100, startSec: 1, startUsec: 0)
    let pid2 = BrowserLiveProcessIdentity(pid: 200, startSec: 1, startUsec: 0)
    let separated = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [
        .init(
          worktreeRoot: "/repo", port: 8080, identity: pid1,
          bindings: [.specific(.ipv4("127.0.0.1"))]),
        .init(
          worktreeRoot: "/repo", port: 8080, identity: pid2,
          bindings: [.specific(.ipv4("127.0.0.2"))]),
      ],
      ownershipByPort: [:])
    XCTAssertEqual(separated.count, 2)
    let stdMatch = try XCTUnwrap(separated.first { $0.observedKey.baseHost == "localhost" })
    let customMatch = try XCTUnwrap(separated.first { $0.observedKey.baseHost == "127.0.0.2" })
    XCTAssertEqual(stdMatch.identity, pid1)
    XCTAssertEqual(stdMatch.probeAddresses, [.ipv4("127.0.0.1")])
    XCTAssertEqual(customMatch.identity, pid2)
    XCTAssertEqual(customMatch.displayHost, "127.0.0.2")
    XCTAssertEqual(customMatch.probeAddresses, [.ipv4("127.0.0.2")])

    // 単一 PID が同一ポートで 127.0.0.1 と 127.0.0.2 を併有しても probeAddresses を結合しない。
    let dualPID = BrowserLiveProcessIdentity(pid: 300, startSec: 1, startUsec: 0)
    let splitSingle = SystemBrowserLiveProcessScanner.resolveObservedSockets(
      [
        .init(
          worktreeRoot: "/repo", port: 8081, identity: dualPID,
          bindings: [.specific(.ipv4("127.0.0.1")), .specific(.ipv4("127.0.0.2"))])
      ],
      ownershipByPort: [:])
    XCTAssertEqual(splitSingle.count, 2)
    XCTAssertEqual(
      Set(splitSingle.map(\.observedKey)),
      [
        BrowserLiveObservedKey(worktreeRoot: "/repo", baseHost: "localhost", port: 8081),
        BrowserLiveObservedKey(worktreeRoot: "/repo", baseHost: "127.0.0.2", port: 8081),
      ])
    XCTAssertEqual(
      splitSingle.first { $0.observedKey.baseHost == "localhost" }?.probeAddresses,
      [.ipv4("127.0.0.1")])
    XCTAssertEqual(
      splitSingle.first { $0.observedKey.baseHost == "127.0.0.2" }?.probeAddresses,
      [.ipv4("127.0.0.2")])
  }

  private func bindIPv4MappedIPv6Loopback() throws -> (Int32, UInt16) {
    var skippedFDs: [Int32] = []
    defer {
      for fd in skippedFDs { Darwin.close(fd) }
    }
    for _ in 0..<8 {
      let (fd, port) = try bindSingleIPv4MappedIPv6Loopback()
      if !BrowserLivePortFilter.isExcludedPort(port) {
        return (fd, port)
      }
      skippedFDs.append(fd)
    }
    throw POSIXError(.EADDRINUSE)
  }

  private func bindSingleIPv4MappedIPv6Loopback() throws -> (Int32, UInt16) {
    let fd = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var no: Int32 = 0
    _ = setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &no, socklen_t(MemoryLayout<Int32>.size))
    var yes: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in6()
    addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    addr.sin6_family = sa_family_t(AF_INET6)
    addr.sin6_port = 0
    addr.sin6_addr = makeIPv6("::ffff:127.0.0.1")

    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
    guard bound == 0, Darwin.listen(fd, 4) == 0 else {
      let err = POSIXErrorCode(rawValue: errno) ?? .EIO
      Darwin.close(fd)
      throw POSIXError(err)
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
