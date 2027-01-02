import CryptoKit
import Foundation

public final class RelaySocket: NSObject, @unchecked Sendable {
  public enum Role: Sendable {
    case mac(token: Data, allowing: [RegistrationSecret])
    case device(RegistrationSecret)
  }

  public enum Event: Sendable {
    case opened
    case ended(Ending)
  }

  public enum Ending: Equatable, Sendable {
    case refused
    case absent
    case missing
    case limitReached
    case noNetwork
    case unreachable
    case closed
    case lost
  }

  private static let longestMessage = 65_537

  private let queue: DispatchQueue
  private let request: URLRequest
  private var session: URLSession?
  private var task: URLSessionWebSocketTask?
  private var report: (@Sendable (Event) -> Void)?
  private var isOpen = false

  public init(to relay: URL, as role: Role, queue: DispatchQueue) {
    self.queue = queue
    request = role.request(to: relay)
  }

  public override var description: String { "\(Self.self)" }

  // 渡した処理は、queue の上で呼ばれる。終わりは 1 回だけ伝える。
  public func open(_ report: @escaping @Sendable (Event) -> Void) {
    dispatchPrecondition(condition: .onQueue(queue))
    self.report = report
    let delegateQueue = OperationQueue()
    delegateQueue.underlyingQueue = queue
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    let session = URLSession(
      configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    let task = session.webSocketTask(with: request)
    task.maximumMessageSize = Self.longestMessage
    (self.session, self.task) = (session, task)
    task.resume()
  }

  // 次のメッセージを 1 つだけ受け取る。
  public func receive(_ deliver: @escaping @Sendable (Data) -> Void) {
    dispatchPrecondition(condition: .onQueue(queue))
    task?.receive { [weak self] result in
      guard let self, report != nil else { return }
      switch result {
      case .success(.data(let bytes)): deliver(bytes)
      case .success: end(.closed)
      // 理由は、接続の終わりの通知で分かる。
      case .failure: break
      }
    }
  }

  public func send(_ bytes: Data, then sent: @escaping @Sendable () -> Void) {
    dispatchPrecondition(condition: .onQueue(queue))
    var rest = bytes[...]
    while !rest.isEmpty {
      let message = rest.prefix(Self.longestMessage)
      rest = rest.dropFirst(message.count)
      let isLast = rest.isEmpty
      task?.send(.data(Data(message))) { error in
        if isLast, error == nil { sent() }
      }
    }
  }

  public func ping(_ answered: @escaping @Sendable () -> Void) {
    dispatchPrecondition(condition: .onQueue(queue))
    task?.sendPing { error in
      if error == nil { answered() }
    }
  }

  public func close() {
    dispatchPrecondition(condition: .onQueue(queue))
    report = nil
    // 開く途中で取り消すと、開いた接続が残ることがある。開き終えてから閉じる。
    if isOpen { task?.cancel(with: .goingAway, reason: nil) }
    session?.finishTasksAndInvalidate()
    (session, task) = (nil, nil)
  }

  private func end(_ ending: Ending) {
    let report = report
    close()
    report?(.ended(ending))
  }

  private func ending(_ error: (any Error)?, _ response: URLResponse?) -> Ending {
    if isOpen { return .lost }
    if let response = response as? HTTPURLResponse { return Ending(response) }
    switch (error as? URLError)?.code {
    case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .noNetwork
    default: return .unreachable
    }
  }
}

extension RelaySocket: URLSessionWebSocketDelegate {
  public func urlSession(
    _: URLSession, webSocketTask task: URLSessionWebSocketTask, didOpenWithProtocol _: String?
  ) {
    isOpen = true
    guard let report else { return task.cancel(with: .goingAway, reason: nil) }
    report(.opened)
  }

  public func urlSession(
    _: URLSession, webSocketTask _: URLSessionWebSocketTask,
    didCloseWith _: URLSessionWebSocketTask.CloseCode, reason _: Data?
  ) {
    end(.closed)
  }

  public func urlSession(
    _: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    end(ending(error, task.response))
  }

  public func urlSession(
    _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
    newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

extension RelaySocket.Ending {
  fileprivate init(_ response: HTTPURLResponse) {
    self =
      switch (response.value(forHTTPHeaderField: "Orbe-Relay"), response.statusCode) {
      case ("refused", _): .refused
      case ("absent", _): .absent
      case (nil, 404): .missing
      case (nil, 429): .limitReached
      default: .unreachable
      }
  }
}

extension RelaySocket.Role {
  fileprivate func request(to relay: URL) -> URLRequest {
    var address = URLComponents()
    address.scheme = relay.scheme == "https" ? "wss" : "ws"
    address.encodedHost = URLComponents(url: relay, resolvingAgainstBaseURL: false)?.encodedHost
    address.port = relay.port
    address.path = path
    var request = URLRequest(url: address.url ?? relay)
    request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
    for (name, value) in headers(for: relay) { request.setValue(value, forHTTPHeaderField: name) }
    return request
  }

  private static var userAgent: String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    return "Orbe/\(version ?? "dev")"
  }

  private var path: String {
    switch self {
    case .mac: "/1/mac"
    case .device: "/1/device"
    }
  }

  private func headers(for relay: URL) -> [String: String] {
    switch self {
    case .mac(let token, let secrets):
      [
        "Orbe-Token": token.base64URL,
        "Orbe-Allow": secrets.map { Self.entry(of: $0, for: relay) }.joined(separator: ","),
      ]
    case .device(let secret): ["Orbe-Token": secret.relayToken(for: relay).base64URL]
    }
  }

  private static func entry(of secret: RegistrationSecret, for relay: URL) -> String {
    secret.registrationId.base64URL + ":"
      + Data(SHA256.hash(data: secret.relayToken(for: relay))).base64URL
  }
}

extension RelaySocket: SecretHolding {}
extension RelaySocket.Role: SecretHolding {}
