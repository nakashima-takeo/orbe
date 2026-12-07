import Darwin
import Foundation

/// `O_NONBLOCK` リスナーを直列キュー＋`DispatchSourceRead` で管理し、`cancelHandler` 1 箇所だけで
/// `Darwin.close(fd)` する共通土台（`ControlServer.swift` と同じ規律）。
/// `stop()` は冪等で `close` 完了まで待ち、受け入れたクライアント FD には `SO_NOSIGPIPE` を設定する。
final class LoopbackListener: @unchecked Sendable {
  private let queue: DispatchQueue
  private var listenFD: Int32
  private var acceptSource: DispatchSourceRead?
  private var onAccept: ((Int32) -> Void)?
  private let closeDone = DispatchSemaphore(value: 0)
  let port: UInt16

  init(label: String, port: UInt16 = 0) throws {
    let (fd, boundPort) = try Self.bindLoopback(port: port, listenBacklog: 16)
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
    // queue 上で最後の強参照が落ちた場合に備え、deinit では queue.sync を使わず cancel のみ行う。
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
      Self.configureClient(client)
      onAccept(client)
    }
  }

  private static func configureClient(_ fd: Int32) {
    // accept した FD は listener の O_NONBLOCK を継承するため、ブロッキング I/O へ戻す。
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 {
      _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
    }
    // テストプロセス（xctest）には SIGPIPE 無視がないため、切断競合での異常終了を防ぐ。
    var noSigPipe: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var tv = timeval(tv_sec: 2, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
  }

  static func bindLoopback(port: UInt16, listenBacklog: Int32?) throws -> (Int32, UInt16) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var yes: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    let listenOK = listenBacklog.map { listen(fd, $0) == 0 } ?? true
    guard bound == 0, listenOK else {
      Darwin.close(fd)
      throw POSIXError(.EADDRINUSE)
    }

    var actual = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &actual) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(fd, $0, &len)
      }
    }
    return (fd, UInt16(bigEndian: actual.sin_port))
  }
}

/// 外部通信ゼロで `http://127.0.0.1:<port>` を提供するテスト用ループバック HTTP サーバー。
final class LocalLoopbackHTTPServer: @unchecked Sendable {
  enum Route: Sendable {
    /// 200 OK で全本文を返して接続を閉じる通常応答。
    case html(String)
    /// 任意のステータス・Content-Type・追加ヘッダ・バイナリ本文を返す応答（CSP・500・text/plain・DL 用）。
    case response(status: String, contentType: String, headers: [(String, String)] = [], body: Data)
    /// 指定バイト数だけ先に送って接続を保留するバイナリ応答（進行中ダウンロードのキャンセル検証用）。
    case partialBinary(
      contentType: String, headers: [(String, String)] = [], head: Data, totalLength: Int)
    /// `Transfer-Encoding: chunked`（`Content-Length` なし）で複数チャンクを送る応答。
    /// `holdOpen: true` 時は終端チャンクを送らず接続を保留する。
    case chunked(
      contentType: String, headers: [(String, String)] = [], chunks: [Data],
      holdOpen: Bool = false)
    /// 302 Found リダイレクト応答（`Cache-Control: no-store` 付き）。
    case redirect(String)
    /// リクエスト受理後に応答を返さず接続を保留する（暫定遷移の検証用）。
    case hang
    /// 200 OK ヘッダと先頭本文だけ送って残余を保留し、コミット済み・読込継続中を作る。
    case partial(String)
    /// リクエストごとに順次応答を切り替え、末尾以降は最後の応答を返す。
    case sequence([Route])
  }

  private let responses: [String: Route]
  private let heldLock = NSLock()
  private var heldClients: [Int32] = []
  private var sequenceIndices: [String: Int] = [:]
  private var requestCounts: [String: Int] = [:]
  private var stopped = false
  private let listener: LoopbackListener
  let port: UInt16

  convenience init(port: UInt16 = 0, routes: [String: String]) throws {
    try self.init(port: port, responses: routes.mapValues(Route.html))
  }

  init(port: UInt16 = 0, responses: [String: Route]) throws {
    self.responses = responses
    let created = try LoopbackListener(label: "dev.orbe.test.http-loopback", port: port)
    self.listener = created
    self.port = created.port
    created.start { [weak self] client in
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        guard let self else {
          Darwin.close(client)
          return
        }
        self.handleClient(client)
      }
    }
  }

  deinit {
    closeHeldConnections()
  }

  /// 一時的に空きポートを確保して即閉じ、ECONNREFUSED を起こす未起動ポート番号を返す。
  static func reserveClosedPort() throws -> UInt16 {
    let (fd, boundPort) = try LoopbackListener.bindLoopback(port: 0, listenBacklog: nil)
    Darwin.close(fd)
    return boundPort
  }

  /// 互いに重複しない未起動ポート番号を `count` 個確保して即閉じる。
  static func reserveClosedPorts(_ count: Int) throws -> [UInt16] {
    var fds: [Int32] = []
    var ports: [UInt16] = []
    fds.reserveCapacity(count)
    ports.reserveCapacity(count)
    defer {
      for fd in fds { Darwin.close(fd) }
    }
    for _ in 0..<count {
      let (fd, port) = try LoopbackListener.bindLoopback(port: 0, listenBacklog: nil)
      fds.append(fd)
      ports.append(port)
    }
    return ports
  }

  func url(for path: String) -> URL {
    URL(string: "http://127.0.0.1:\(port)\(path)")!
  }

  func requestCount(for path: String) -> Int {
    heldLock.withLock { requestCounts[path, default: 0] }
  }

  func stop() {
    closeHeldConnections()
    listener.stop()
  }

  private func closeHeldConnections() {
    let openClients: [Int32] = heldLock.withLock {
      stopped = true
      let copy = heldClients
      heldClients.removeAll()
      return copy
    }
    for client in openClients {
      shutdown(client, SHUT_RDWR)
      Darwin.close(client)
    }
  }

  private func holdOrClose(_ fd: Int32) {
    let shouldClose: Bool = heldLock.withLock {
      if stopped { return true }
      heldClients.append(fd)
      return false
    }
    if shouldClose {
      Darwin.close(fd)
    }
  }

  private func handleClient(_ fd: Int32) {
    guard let requestData = readRequestHeader(from: fd),
      let request = String(bytes: requestData, encoding: .utf8)
    else {
      Darwin.close(fd)
      return
    }
    let path =
      request.split(separator: "\r\n").first?
      .split(separator: " ").dropFirst().first.map(String.init) ?? "/"
    let route = resolveRoute(for: path)
    sendRoute(route, to: fd)
  }

  private func readRequestHeader(from fd: Int32) -> Data? {
    let maxHeaderBytes = 16 * 1024
    let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while received.count < maxHeaderBytes {
      let count = read(fd, &buffer, min(buffer.count, maxHeaderBytes - received.count))
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { break }
      received.append(buffer, count: count)
      if let end = received.range(of: delimiter)?.upperBound {
        return received.prefix(upTo: end)
      }
    }
    return received.isEmpty ? nil : received
  }

  private func resolveRoute(for path: String) -> Route? {
    let matchedKey: String
    let route: Route
    if let exact = responses[path] {
      matchedKey = path
      route = exact
    } else if let queryIndex = path.firstIndex(of: "?") {
      let base = path[..<queryIndex]
      let fallbackKey = base.isEmpty ? "/" : String(base)
      guard let fallback = responses[fallbackKey] else { return nil }
      matchedKey = fallbackKey
      route = fallback
    } else {
      return nil
    }
    heldLock.withLock { requestCounts[matchedKey, default: 0] += 1 }
    guard case .sequence(let steps) = route, !steps.isEmpty else { return route }
    let index: Int = heldLock.withLock {
      let current = sequenceIndices[matchedKey, default: 0]
      sequenceIndices[matchedKey] = current + 1
      return current
    }
    return steps[min(index, steps.count - 1)]
  }

  private func sendRoute(_ route: Route?, to fd: Int32) {
    switch route {
    case .hang:
      holdOrClose(fd)
    case .partial(let body):
      let payload = Data(body.utf8)
      let header = makeHeader(
        contentType: "text/html; charset=utf-8", trailing: "Content-Length: \(payload.count + 4096)"
      )
      writeAll(header + payload, to: fd)
      holdOrClose(fd)
    case .html(let body):
      sendAndClose(
        status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(body.utf8), to: fd)
    case .response(let status, let contentType, let headers, let body):
      sendAndClose(status: status, contentType: contentType, headers: headers, body: body, to: fd)
    case .partialBinary(let contentType, let headers, let head, let totalLength):
      let header = makeHeader(
        contentType: contentType, headers: headers,
        trailing: "Content-Length: \(max(head.count, totalLength))")
      writeAll(header + head, to: fd)
      holdOrClose(fd)
    case .chunked(let contentType, let headers, let chunks, let holdOpen):
      var wire = makeHeader(
        contentType: contentType, headers: headers, trailing: "Transfer-Encoding: chunked")
      for chunk in chunks where !chunk.isEmpty {
        wire.append(Data("\(String(chunk.count, radix: 16))\r\n".utf8))
        wire.append(chunk)
        wire.append(Data("\r\n".utf8))
      }
      if holdOpen {
        writeAll(wire, to: fd)
        holdOrClose(fd)
      } else {
        wire.append(Data("0\r\n\r\n".utf8))
        writeAll(wire, to: fd)
        closeGracefully(fd)
      }
    case .redirect(let location):
      sendAndClose(
        status: "302 Found", contentType: nil,
        headers: [("Location", location), ("Cache-Control", "no-store")], body: Data(), to: fd)
    case .sequence(let steps):
      sendRoute(steps.first, to: fd)
    case nil:
      sendAndClose(status: "404 Not Found", contentType: "text/html; charset=utf-8", to: fd)
    }
  }

  private func makeHeader(
    status: String = "200 OK", contentType: String?,
    headers: [(String, String)] = [], trailing: String
  ) -> Data {
    let typeLine = contentType.map { "Content-Type: \($0)\r\n" } ?? ""
    let extra = headers.map { "\($0.0): \($0.1)\r\n" }.joined()
    return Data(
      "HTTP/1.1 \(status)\r\n\(typeLine)\(extra)\(trailing)\r\nConnection: close\r\n\r\n".utf8)
  }

  private func sendAndClose(
    status: String, contentType: String?, headers: [(String, String)] = [],
    body: Data = Data(), to fd: Int32
  ) {
    let header = makeHeader(
      status: status, contentType: contentType, headers: headers,
      trailing: "Content-Length: \(body.count)")
    writeAll(header + body, to: fd)
    closeGracefully(fd)
  }

  private func closeGracefully(_ fd: Int32) {
    _ = shutdown(fd, SHUT_WR)
    Darwin.close(fd)
  }

  private func writeAll(_ data: Data, to fd: Int32) {
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var written = 0
      while written < data.count {
        let n = write(fd, base.advanced(by: written), data.count - written)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { break }
        written += n
      }
    }
  }
}
