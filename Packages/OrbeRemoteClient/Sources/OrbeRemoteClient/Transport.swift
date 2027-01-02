import Foundation
import Network
import OrbeRemoteWire

enum TransportEvent: Sendable {
  case opened
  case received(Data)
  case ended(MacConnection.SecuringFailure)
}

// どのメソッドも、渡した処理も、作るときに渡したキューの上で動く。
protocol Transport: Sendable {
  func open(_ report: @escaping @Sendable (TransportEvent) -> Void)
  func receive(_ report: @escaping @Sendable (TransportEvent) -> Void)
  func send(_ bytes: Data, then sent: @escaping @Sendable () -> Void)
  func close()
}

struct TailscaleTransport: Transport {
  private static let chunkLength = 1 << 16

  private let connection: NWConnection
  private let queue: DispatchQueue

  init?(host: String, port: UInt16, queue: DispatchQueue) {
    guard let address = IPv6Address(host) else { return nil }
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    connection = NWConnection(
      host: .ipv6(address), port: NWEndpoint.Port(integerLiteral: port),
      using: NWParameters(tls: nil, tcp: tcp))
    self.queue = queue
  }

  func open(_ report: @escaping @Sendable (TransportEvent) -> Void) {
    connection.stateUpdateHandler = { state in
      switch state {
      case .ready: report(.opened)
      case .waiting(let error), .failed(let error): report(.ended(Self.failure(for: error)))
      case .cancelled: report(.ended(.lost))
      case .setup, .preparing: break
      @unknown default: break
      }
    }
    connection.start(queue: queue)
  }

  func receive(_ report: @escaping @Sendable (TransportEvent) -> Void) {
    let limit = Self.chunkLength
    connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, isLast, error in
      if let data { report(.received(data)) }
      if let error { return report(.ended(Self.failure(for: error))) }
      if isLast { report(.ended(.turnedAway)) }
    }
  }

  func send(_ bytes: Data, then sent: @escaping @Sendable () -> Void) {
    connection.send(content: bytes, completion: .contentProcessed { _ in sent() })
  }

  func close() { connection.cancel() }

  private static func failure(for error: NWError) -> MacConnection.SecuringFailure {
    switch error {
    case .posix(.ECONNRESET): .turnedAway
    case .posix(.ECONNREFUSED): .notListening
    case .posix(.ENETDOWN): .unreachable(.noNetwork)
    default: .lost
    }
  }
}

struct RelayTransport: Transport {
  let socket: RelaySocket

  func open(_ report: @escaping @Sendable (TransportEvent) -> Void) {
    socket.open { event in
      switch event {
      case .opened: report(.opened)
      case .ended(let ending): report(.ended(Self.failure(for: ending)))
      }
    }
  }

  func receive(_ report: @escaping @Sendable (TransportEvent) -> Void) {
    socket.receive { report(.received($0)) }
  }

  func send(_ bytes: Data, then sent: @escaping @Sendable () -> Void) {
    socket.send(bytes, then: sent)
  }

  func close() { socket.close() }

  private static func failure(for ending: RelaySocket.Ending) -> MacConnection.SecuringFailure {
    switch ending {
    case .refused: .unreachable(.notRegistered)
    case .absent: .unreachable(.macAbsent)
    case .limitReached: .unreachable(.relayLimit)
    case .noNetwork: .unreachable(.noNetwork)
    case .missing, .unreachable: .unreachable(.relayUnreachable)
    case .closed: .turnedAway
    case .lost: .lost
    }
  }
}
