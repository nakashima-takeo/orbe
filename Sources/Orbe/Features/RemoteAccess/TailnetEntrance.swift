import Darwin
import Foundation
import OrbeRemoteWire

@MainActor
final class TailnetEntrance: RemoteEntrance {
  private static let ports: ClosedRange<UInt16> = 40_000...49_151
  private static let portAttempts = 20
  private static let retryInterval: TimeInterval = 10

  let route = RemoteRoute.tailscale
  private unowned let access: RemoteAccess
  private let monitor: any TailnetAddressMonitoring
  private var listener: RemoteListener?
  private var failure: POSIXError?
  private var cancelRetry: () -> Void = {}

  init(for access: RemoteAccess, watching monitor: any TailnetAddressMonitoring) {
    self.access = access
    self.monitor = monitor
  }

  var endpoint: RemoteEndpoint? {
    listener.map { .tailscale(host: $0.address.text, port: $0.port) }
  }

  var isReady: Bool { listener != nil }

  var status: RemoteAccess.Status {
    if let listener { return .listening(port: listener.port) }
    guard let failure else { return .noTailnet }
    if failure.code == .EADDRINUSE, let port = access.contents?.port { return .portInUse(port) }
    return .failed(RemoteAccess.reason(failure))
  }

  func open() {
    monitor.start { [weak self] in self?.addressDidChange() }
    listen()
  }

  func update(for _: [RegistrationSecret]) {}

  func close() {
    monitor.stop()
    closeListener()
  }

  private func addressDidChange() {
    if let listener, listener.address != monitor.address {
      closeListener()
      access.disconnectAll()
    }
    listen()
    access.refresh()
  }

  private func closeListener() {
    cancelRetry()
    listener?.close()
    listener = nil
  }

  private func listen() {
    guard listener == nil else { return }
    cancelRetry()
    failure = nil
    guard let address = monitor.address else { return }
    do throws(POSIXError) {
      let listener = try bind(to: address)
      accept(from: listener)
      self.listener = listener
    } catch {
      failure = error
      let clock = access.clock
      cancelRetry = clock.schedule(clock.now() + Self.retryInterval, .main) { [weak self] in
        MainActor.assumeIsolated {
          self?.listen()
          self?.access.refresh()
        }
      }
    }
  }

  private func bind(to address: TailnetAddress) throws(POSIXError) -> RemoteListener {
    if let port = access.contents?.port {
      return try RemoteListener(address: address, port: port, reusesAddress: true)
    }
    for _ in 1..<Self.portAttempts {
      do throws(POSIXError) {
        return try chooseListener(at: address)
      } catch  where error.code == .EADDRINUSE {
        continue
      }
    }
    return try chooseListener(at: address)
  }

  private func chooseListener(at address: TailnetAddress) throws(POSIXError) -> RemoteListener {
    // SO_REUSEADDR を付けると、ほかのアプリが全アドレスで使っている番号でも開けてしまう。
    let listener = try RemoteListener(
      address: address, port: .random(in: Self.ports), reusesAddress: false)
    access.change { $0.port = listener.port }
    return listener
  }

  private func accept(from listener: RemoteListener) {
    let visitorCount = access.visitorCount
    listener.start(from: access.peers) { [weak self, weak listener] descriptor in
      let hasRoom = visitorCount.withLock { count in
        guard count < RemoteAccess.visitorLimit else { return false }
        count += 1
        return true
      }
      guard hasRoom else {
        Darwin.close(descriptor)
        return
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, let listener, listener === self.listener else {
            Darwin.close(descriptor)
            visitorCount.withLock { $0 -= 1 }
            return
          }
          let queue = DispatchQueue(label: "dev.orbe.remote.connection")
          guard let socket = SocketChannel(fd: descriptor, queue: queue) else {
            visitorCount.withLock { $0 -= 1 }
            return
          }
          self.access.welcome(socket, on: queue)
        }
      }
    }
  }
}
