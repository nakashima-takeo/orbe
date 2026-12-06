import Darwin
import Foundation

/// ループバック限定 HTTP `text/html` プローブの境界。
protocol BrowserLiveHTTPProbing: Sendable {
  func probe(
    addresses: [BrowserLiveProbeAddress],
    displayHost: String,
    port: UInt16
  ) -> BrowserLiveProbeResult
}

/// ループバック限定の非ブロッキング BSD ソケット HTTP プローバ（全体デッドライン 400ms・ヘッダ最大 8KB）。
struct LoopbackBrowserLiveHTTPProber: BrowserLiveHTTPProbing {
  static let defaultTimeoutMs = 400
  static let maxHeaderBytes = 8_192
  static let maxRedirectHops = 2

  private struct RequestTarget {
    let address: BrowserLiveProbeAddress
    let displayHost: String
    let port: UInt16
    let deadlineNs: UInt64
  }

  private enum RawRequestResult {
    case parsed(BrowserLiveHTTPResponseParser.ParsedResponse)
    case nonHTML
    case retryable
  }

  private enum RedirectStep {
    case notRedirect
    case follow(String)
    case reject
  }

  let timeoutMs: Int

  init(timeoutMs: Int = defaultTimeoutMs) {
    self.timeoutMs = max(1, timeoutMs)
  }

  func probe(
    addresses: [BrowserLiveProbeAddress],
    displayHost: String,
    port: UInt16
  ) -> BrowserLiveProbeResult {
    guard port > 0, Self.isSafeHostHeader(displayHost) else { return .nonHTML }
    let validAddresses = addresses.filter(BrowserLivePortFilter.isLoopbackAddress)
    guard !validAddresses.isEmpty else { return .nonHTML }

    let deadlineNs = DispatchTime.now().uptimeNanoseconds &+ UInt64(timeoutMs) &* 1_000_000
    var sawNonHTML = false
    for address in validAddresses {
      guard Self.remainingMs(until: deadlineNs) > 0 else { return .retryable }
      let target = RequestTarget(
        address: address, displayHost: displayHost, port: port, deadlineNs: deadlineNs)
      switch probeTarget(target) {
      case .html:
        let resolvedHost = sawNonHTML ? address.hostString : nil
        return .html(resolvedHost: resolvedHost)
      case .nonHTML:
        sawNonHTML = true
      case .retryable:
        continue
      }
    }
    return sawNonHTML ? .nonHTML : .retryable
  }

  private func probeTarget(_ target: RequestTarget) -> BrowserLiveProbeResult {
    var currentPath = "/"
    var hopsRemaining = Self.maxRedirectHops

    while true {
      switch performRequest(method: "HEAD", path: currentPath, target: target) {
      case .retryable:
        return .retryable
      case .nonHTML:
        return .nonHTML
      case .parsed(let headResp):
        switch nextRedirectStep(
          for: headResp, currentPath: currentPath, target: target, hopsRemaining: hopsRemaining)
        {
        case .follow(let path):
          hopsRemaining -= 1
          currentPath = path
          continue
        case .reject:
          return .nonHTML
        case .notRedirect:
          break
        }
        guard BrowserLiveHTTPResponseParser.shouldFallbackToGET(afterHead: headResp) else {
          return BrowserLiveHTTPResponseParser.classifyFinal(headResp)
        }
        switch performRequest(method: "GET", path: currentPath, target: target) {
        case .retryable: return .retryable
        case .nonHTML: return .nonHTML
        case .parsed(let getResp):
          switch nextRedirectStep(
            for: getResp, currentPath: currentPath, target: target, hopsRemaining: hopsRemaining)
          {
          case .follow(let path):
            hopsRemaining -= 1
            currentPath = path
            continue
          case .reject:
            return .nonHTML
          case .notRedirect:
            return BrowserLiveHTTPResponseParser.classifyFinal(getResp)
          }
        }
      }
    }
  }

  private func nextRedirectStep(
    for response: BrowserLiveHTTPResponseParser.ParsedResponse,
    currentPath: String,
    target: RequestTarget,
    hopsRemaining: Int
  ) -> RedirectStep {
    guard BrowserLiveHTTPResponseParser.isRedirectStatus(response.statusCode) else {
      return .notRedirect
    }
    guard hopsRemaining > 0, let location = response.location,
      let resolved = BrowserLiveHTTPResponseParser.resolveSameOriginRedirect(
        location: location,
        currentPath: currentPath,
        displayHost: target.displayHost,
        port: target.port)
    else { return .reject }
    return .follow(resolved)
  }

  private func performRequest(
    method: String,
    path: String,
    target: RequestTarget
  ) -> RawRequestResult {
    guard
      let fd = Self.openAndConnect(
        address: target.address, port: target.port, deadlineNs: target.deadlineNs)
    else { return .retryable }
    defer { Darwin.close(fd) }

    let hostHeader = BrowserLivePortFilter.hostPortLabel(
      displayHost: target.displayHost, port: target.port)
    let request =
      "\(method) \(path) HTTP/1.1\r\n"
      + "Host: \(hostHeader)\r\n"
      + "Accept: text/html,application/xhtml+xml\r\n"
      + "Connection: close\r\n\r\n"
    guard Self.sendAll(fd: fd, bytes: Array(request.utf8), deadlineNs: target.deadlineNs) else {
      return .retryable
    }
    return Self.readResponseHeaders(fd: fd, deadlineNs: target.deadlineNs)
  }
}

extension LoopbackBrowserLiveHTTPProber {
  private static func openAndConnect(
    address: BrowserLiveProbeAddress,
    port: UInt16,
    deadlineNs: UInt64
  ) -> Int32? {
    let family: Int32 =
      switch address {
      case .ipv4: AF_INET
      case .ipv6: AF_INET6
      }
    let fd = Darwin.socket(family, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }

    var noSigPipe: Int32 = 1
    _ = setsockopt(
      fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      Darwin.close(fd)
      return nil
    }

    if connectSocket(fd: fd, address: address, port: port) == 0 {
      return fd
    }
    guard errno == EINPROGRESS,
      pollSocket(fd: fd, events: Int16(POLLOUT), deadlineNs: deadlineNs)
    else {
      Darwin.close(fd)
      return nil
    }
    var soError: Int32 = 0
    var len = socklen_t(MemoryLayout<Int32>.size)
    guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0, soError == 0 else {
      Darwin.close(fd)
      return nil
    }
    return fd
  }

  private static func connectSocket(
    fd: Int32,
    address: BrowserLiveProbeAddress,
    port: UInt16
  ) -> Int32 {
    switch address {
    case .ipv4(let host):
      var sin = sockaddr_in()
      sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      sin.sin_family = sa_family_t(AF_INET)
      sin.sin_port = port.bigEndian
      guard host.withCString({ inet_pton(AF_INET, $0, &sin.sin_addr) }) == 1,
        (UInt32(bigEndian: sin.sin_addr.s_addr) & 0xFF00_0000) == 0x7F00_0000
      else {
        errno = EINVAL
        return -1
      }
      return withUnsafePointer(to: &sin) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
    case .ipv6(let host):
      var sin6 = sockaddr_in6()
      sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
      sin6.sin6_family = sa_family_t(AF_INET6)
      sin6.sin6_port = port.bigEndian
      guard host.withCString({ inet_pton(AF_INET6, $0, &sin6.sin6_addr) }) == 1 else {
        errno = EINVAL
        return -1
      }
      let isLoopback = withUnsafeBytes(of: &sin6.sin6_addr) { raw in
        raw.count == 16 && raw[0..<15].allSatisfy { $0 == 0 } && raw[15] == 1
      }
      guard isLoopback else {
        errno = EINVAL
        return -1
      }
      return withUnsafePointer(to: &sin6) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
      }
    }
  }

  private static func sendAll(fd: Int32, bytes: [UInt8], deadlineNs: UInt64) -> Bool {
    var sent = 0
    while sent < bytes.count {
      let written = bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return -1 }
        return Darwin.send(fd, base.advanced(by: sent), bytes.count - sent, 0)
      }
      if written > 0 {
        sent += written
        continue
      }
      if written < 0 && errno == EINTR { continue }
      if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        guard pollSocket(fd: fd, events: Int16(POLLOUT), deadlineNs: deadlineNs) else {
          return false
        }
        continue
      }
      return false
    }
    return true
  }

  private static func readResponseHeaders(fd: Int32, deadlineNs: UInt64) -> RawRequestResult {
    var buffer: [UInt8] = []
    buffer.reserveCapacity(1024)
    var chunk = [UInt8](repeating: 0, count: 1024)

    while buffer.count < maxHeaderBytes {
      let toRead = min(chunk.count, maxHeaderBytes - buffer.count)
      let received = chunk.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress else { return -1 }
        return Darwin.recv(fd, base, toRead, 0)
      }
      if received > 0 {
        buffer.append(contentsOf: chunk[0..<received])
        switch BrowserLiveHTTPResponseParser.parse(buffer) {
        case .parsed(let response): return .parsed(response)
        case .nonHTTP: return .nonHTML
        case .incomplete:
          if buffer.count >= maxHeaderBytes { return .nonHTML }
        }
        continue
      }
      if received == 0 {
        return .retryable
      }
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK {
        guard pollSocket(fd: fd, events: Int16(POLLIN), deadlineNs: deadlineNs) else {
          return .retryable
        }
        continue
      }
      return .retryable
    }
    return .nonHTML
  }

  private static func pollSocket(fd: Int32, events: Int16, deadlineNs: UInt64) -> Bool {
    while true {
      let remaining = remainingMs(until: deadlineNs)
      guard remaining > 0 else { return false }
      var pfd = pollfd(fd: fd, events: events, revents: 0)
      let ret = Darwin.poll(&pfd, 1, Int32(min(remaining, Int(Int32.max))))
      if ret < 0 && errno == EINTR { continue }
      guard ret > 0 else { return false }
      if (pfd.revents & Int16(POLLNVAL)) != 0 { return false }
      return (pfd.revents & (events | Int16(POLLHUP) | Int16(POLLERR))) != 0
    }
  }

  private static func remainingMs(until deadlineNs: UInt64) -> Int {
    let now = DispatchTime.now().uptimeNanoseconds
    guard deadlineNs > now else { return 0 }
    let diffNs = deadlineNs - now
    return Int((diffNs + 999_999) / 1_000_000)
  }

  private static func isSafeHostHeader(_ host: String) -> Bool {
    !host.isEmpty && host.unicodeScalars.allSatisfy { $0.value >= 0x21 && $0.value <= 0x7E }
  }
}
