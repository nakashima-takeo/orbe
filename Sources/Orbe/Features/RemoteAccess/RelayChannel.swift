import Foundation
import OrbeRemoteWire

// 中継への待機の接続。デバイスの最初のメッセージが届くと、そのデバイスとの接続になる。
protocol RelayWaiting: ByteChannel {
  var queue: DispatchQueue { get }

  func wait(_ report: @escaping @MainActor (RelayChannel.Event) -> Void)
  func ping(_ answered: @escaping @MainActor () -> Void)
  func cancel()
}

final class RelayChannel: RelayWaiting {
  enum Event {
    case opened
    case paired
    case ended(RelaySocket.Ending)
  }

  typealias Make = (RelayInstallation, [RegistrationSecret]) -> any RelayWaiting

  private static let longestUnsent = 8 << 20

  let queue = DispatchQueue(label: "dev.orbe.remote.relay")
  private let socket: RelaySocket
  private var report: ((Event) -> Void)?
  private weak var owner: (any ControlChannelOwner)?
  private var first: Data?
  private var unsentCount = 0
  private var hasEnded = false

  init(to relay: RelayInstallation, allowing secrets: [RegistrationSecret]) {
    socket = RelaySocket(
      to: relay.url, as: .mac(token: relay.token, allowing: secrets), queue: queue)
  }

  func wait(_ report: @escaping @MainActor (Event) -> Void) {
    queue.async {
      self.report = { event in
        DispatchQueue.main.async { MainActor.assumeIsolated { report(event) } }
      }
      self.openSocket()
    }
  }

  func ping(_ answered: @escaping @MainActor () -> Void) {
    queue.async {
      self.socket.ping { DispatchQueue.main.async { MainActor.assumeIsolated { answered() } } }
    }
  }

  func cancel() { queue.async { self.close() } }

  func open(for owner: any ControlChannelOwner) {
    guard !hasEnded else { return owner.channelDidClose() }
    self.owner = owner
    if let first {
      self.first = nil
      owner.channelDidReceive(first, validUntil: nil)
    }
    if !hasEnded { receive() }
  }

  func send(_ bytes: Data) {
    guard !bytes.isEmpty, !hasEnded else { return }
    unsentCount += bytes.count
    guard unsentCount <= Self.longestUnsent else {
      socket.close()
      return end(.lost)
    }
    socket.send(bytes) { [weak self] in self?.unsentCount -= bytes.count }
  }

  func close() {
    hasEnded = true
    socket.close()
  }

  private func openSocket() {
    socket.open { [weak self] event in
      switch event {
      case .opened:
        self?.report?(.opened)
        self?.receive()
      case .ended(let ending): self?.end(ending)
      }
    }
  }

  private func receive() {
    socket.receive { [weak self] bytes in self?.didReceive(bytes) }
  }

  private func didReceive(_ bytes: Data) {
    guard let owner else {
      first = bytes
      report?(.paired)
      return
    }
    owner.channelDidReceive(bytes, validUntil: nil)
    if !hasEnded { receive() }
  }

  private func end(_ ending: RelaySocket.Ending) {
    guard !hasEnded else { return }
    hasEnded = true
    if let owner { owner.channelDidClose() } else { report?(.ended(ending)) }
  }
}
