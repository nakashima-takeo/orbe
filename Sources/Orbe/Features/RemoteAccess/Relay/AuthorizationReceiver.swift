import Darwin
import Foundation

final class AuthorizationReceiver: @unchecked Sendable {
  private final class Visitor {
    let descriptor: Int32
    let source: DispatchSourceRead
    var line = Data()
    var isAnswered = false
    var cancelDeadline: () -> Void = {}

    init(_ descriptor: Int32, on queue: DispatchQueue) {
      self.descriptor = descriptor
      source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
      source.setCancelHandler { Darwin.close(descriptor) }
    }
  }

  private static let path = "/callback"
  private static let lineLimit = 8 * 1024
  private static let visitorLimit = 16
  private static let visitorLifetime: TimeInterval = 5

  let redirectURI: String
  private let state: String
  private let page: Data
  private let clock: TimerClock
  private let received: @MainActor ([URLQueryItem]) -> Void
  private let queue = DispatchQueue(label: "dev.orbe.relay.authorization")
  private let source: DispatchSourceRead
  private let closed = DispatchGroup()
  private var visitors: [Visitor] = []
  private var isFinished = false

  init(
    state: String, language: Language, clock: TimerClock,
    received: @escaping @MainActor ([URLQueryItem]) -> Void
  ) throws(POSIXError) {
    let (descriptor, port) = try Self.listen()
    redirectURI = "http://127.0.0.1:\(port)\(Self.path)"
    self.state = state
    page = Self.page(language)
    self.clock = clock
    self.received = received
    source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
    source.setEventHandler { [self] in accept(from: descriptor) }
    closed.enter()
    source.setCancelHandler { [closed] in
      Darwin.close(descriptor)
      closed.leave()
    }
    source.resume()
  }

  func close() {
    queue.sync {
      isFinished = true
      source.cancel()
    }
    closed.wait()
  }

  private static func listen() throws(POSIXError) -> (descriptor: Int32, port: UInt16) {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw lastError }
    var name = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    name.sin_len = UInt8(length)
    name.sin_family = sa_family_t(AF_INET)
    name.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
    let isListening = withUnsafeMutablePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { name in
        prepare(descriptor) && bind(descriptor, name, length) == 0
          && getsockname(descriptor, name, &length) == 0
          && Darwin.listen(descriptor, SOMAXCONN) == 0
      }
    }
    guard isListening else {
      let error = lastError
      Darwin.close(descriptor)
      throw error
    }
    return (descriptor, UInt16(bigEndian: name.sin_port))
  }

  private static var lastError: POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }

  private static func prepare(_ descriptor: Int32) -> Bool {
    var isEnabled: Int32 = 1
    return fcntl(descriptor, F_SETFD, FD_CLOEXEC) >= 0
      && fcntl(descriptor, F_SETFL, O_NONBLOCK) >= 0
      && setsockopt(
        descriptor, SOL_SOCKET, SO_NOSIGPIPE, &isEnabled,
        socklen_t(MemoryLayout<Int32>.size)) == 0
  }

  private func accept(from listener: Int32) {
    let descriptor = Darwin.accept(listener, nil, nil)
    guard descriptor >= 0 else { return }
    guard Self.prepare(descriptor) else {
      Darwin.close(descriptor)
      return
    }
    // 新しい方を断ると、黙った接続で枠をふさがれたときに、本物の結果を受け取れない。
    if visitors.count == Self.visitorLimit { dismiss(visitors[0]) }
    let visitor = Visitor(descriptor, on: queue)
    visitors.append(visitor)
    visitor.source.setEventHandler { [self] in read(from: visitor) }
    visitor.cancelDeadline = clock.schedule(clock.now() + Self.visitorLifetime, queue) { [self] in
      dismiss(visitor)
    }
    visitor.source.resume()
  }

  private func dismiss(_ visitor: Visitor) {
    visitor.cancelDeadline()
    visitor.source.cancel()
    visitors.removeAll { $0 === visitor }
  }

  private func read(from visitor: Visitor) {
    var buffer = [UInt8](repeating: 0, count: Self.lineLimit)
    let count = recv(visitor.descriptor, &buffer, buffer.count, 0)
    guard count > 0 else {
      if count == 0 || errno != EAGAIN { dismiss(visitor) }
      return
    }
    guard !visitor.isAnswered else { return }
    visitor.line += buffer[..<count]
    if let end = visitor.line.firstIndex(of: UInt8(ascii: "\n")), end < Self.lineLimit {
      answer(visitor, to: visitor.line[..<end])
    } else if visitor.line.count >= Self.lineLimit {
      dismiss(visitor)
    }
  }

  private func answer(_ visitor: Visitor, to line: Data) {
    let result = isFinished ? nil : parse(line)
    let reply = result == nil ? Self.notFound : page
    _ = reply.withUnsafeBytes { send(visitor.descriptor, $0.baseAddress, $0.count, 0) }
    // すぐに閉じると、読み残したヘッダーのためにリセットが送られ、ブラウザーが応答を表示できない。
    shutdown(visitor.descriptor, SHUT_WR)
    visitor.isAnswered = true
    visitor.line = Data()
    guard let result else { return }
    isFinished = true
    source.cancel()
    DispatchQueue.main.async { [received] in
      MainActor.assumeIsolated { received(result) }
    }
  }

  private func parse(_ line: Data) -> [URLQueryItem]? {
    let words = String(bytes: line, encoding: .utf8)?.split(separator: " ") ?? []
    guard words.count == 3, words[0] == "GET", let target = URLComponents(string: String(words[1])),
      target.path == Self.path, let items = target.queryItems
    else { return nil }
    guard items.filter({ $0.name == "state" }).map(\.value) == [state],
      items.filter({ $0.name == "code" }).count <= 1
    else { return nil }
    return items
  }

  private static let notFound = response("404 Not Found", "")

  private static func page(_ language: Language) -> Data {
    response(
      "200 OK",
      """
      <!doctype html><html lang="\(language.rawValue)"><meta charset="utf-8">\
      <meta name="color-scheme" content="light dark"><title>Orbe</title>\
      <p>\(L10n.string(.relayAuthorizationReceived, language))</p></html>
      """)
  }

  private static func response(_ status: String, _ body: String) -> Data {
    let lines = [
      "HTTP/1.1 \(status)", "Content-Type: text/html; charset=utf-8",
      "Content-Length: \(body.utf8.count)", "Connection: close", "Cache-Control: no-store",
      "Referrer-Policy: no-referrer", "Content-Security-Policy: default-src 'none'", "", body,
    ]
    return Data(lines.joined(separator: "\r\n").utf8)
  }
}
