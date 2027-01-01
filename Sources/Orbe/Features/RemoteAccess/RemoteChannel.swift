import Foundation
import OrbeRemoteWire
import os

final class RemoteChannel {
  static let longestVisit = 8 << 10
  private static let longestClosing = Duration.seconds(10)

  private enum Stage {
    case handshake(MacHandshake)
    case secured(SecureChannel)
    case ended
  }

  private struct Owner {
    weak var value: (any ControlChannelOwner)?
    let queue: DispatchQueue

    init(_ value: any ControlChannelOwner) {
      self.value = value
      queue = value.queue
    }
  }

  private struct Delivery {
    var asked = 0
    var confirmed = 0
  }

  let queue = DispatchQueue(label: "dev.orbe.remote.connection")
  private let socket: SocketChannel
  private let clock: RemoteClock
  private let delivery = OSAllocatedUnfairLock(initialState: Delivery())
  private var stage: Stage
  private var didFinishHandshake: (@MainActor (SecureSession?) -> Void)?
  private var owner: Owner?
  private var receiveLimit: Int? = longestVisit
  private var receivedCount = 0
  private var sentCount = 0
  private var closesBy: ContinuousClock.Instant?
  private var timer: (deadline: ContinuousClock.Instant, cancel: () -> Void)?

  init?(
    fd: Int32, macKey: MacKey, expecting peer: @escaping (Data) -> ExpectedPeer?,
    clock: RemoteClock
  ) {
    guard let socket = SocketChannel(fd: fd, queue: queue) else { return nil }
    self.socket = socket
    self.clock = clock
    stage = .handshake(macKey.handshake(expecting: peer, queue: queue, clock: clock))
  }

  func start(_ didFinishHandshake: @escaping @MainActor (SecureSession?) -> Void) {
    queue.async {
      self.didFinishHandshake = didFinishHandshake
      self.socket.open(for: self)
    }
  }

  func accept() {
    queue.async { self.receiveLimit = nil }
  }
}

extension RemoteChannel: ControlChannel {
  var isDelivered: Bool { delivery.withLock { $0.asked == $0.confirmed } }

  func open(for owner: any ControlChannelOwner) {
    queue.async {
      self.owner = Owner(owner)
      if case .ended = self.stage { return self.tellOwner { $0.channelDidClose() } }
      self.proceed { secure throws(SecureChannelFailure) in try self.deliver(from: secure) }
    }
  }

  func send(_ bytes: Data) {
    delivery.withLock { $0.asked += 1 }
    queue.async {
      self.sentCount += 1
      guard self.closesBy == nil else { return }
      self.proceed { secure throws(SecureChannelFailure) in try secure.send(bytes) }
    }
  }

  func close() {
    queue.async { self.end() }
  }

  func closeAfterDelivery() {
    queue.async {
      self.closesBy = self.clock.now + Self.longestClosing
      self.proceed { _ in }
    }
  }
}

extension RemoteChannel: ControlChannelOwner {
  func channelDidReceive(_ bytes: Data, validUntil _: ContinuousClock.Instant?) {
    receivedCount += bytes.count
    if let receiveLimit, receivedCount > receiveLimit { return fail() }
    switch stage {
    case .handshake(let handshake): shakeHands(handshake, bytes)
    case .secured:
      proceed { secure throws(SecureChannelFailure) in
        secure.append(bytes)
        try self.deliver(from: secure)
      }
    case .ended: break
    }
  }

  func channelDidDeliver() {}

  func channelDidClose() { fail() }
}

extension RemoteChannel {
  private func shakeHands(_ handshake: MacHandshake, _ bytes: Data) {
    do throws(SecureChannelFailure) {
      guard let secure = try handshake.receive(bytes) else {
        socket.send(handshake.takeOutput())
        return schedule(handshake.deadline)
      }
      stage = .secured(secure)
      reportHandshake(secure.session)
      proceed { _ in }
    } catch {
      fail(error)
    }
  }

  private func proceed(
    _ work: (SecureChannel) throws(SecureChannelFailure) -> Void
  ) {
    guard case .secured(let secure) = stage else { return }
    do throws(SecureChannelFailure) {
      try work(secure)
    } catch {
      return fail(error)
    }
    socket.send(secure.takeOutput())
    guard case .secured = stage else { return }
    if secure.isDelivered { reportDelivery() }
    if let closesBy, secure.isDelivered || clock.now >= closesBy { return fail() }
    schedule(min(secure.deadline, closesBy ?? secure.deadline))
  }

  private func deliver(from secure: SecureChannel) throws(SecureChannelFailure) {
    // 相手を決める前に読むと、古くないことの検査が、決めるのを待つ間の分だけ緩む。
    guard owner != nil else { return }
    while let content = try secure.next() {
      guard closesBy == nil else { continue }
      tellOwner { $0.channelDidReceive(content.bytes, validUntil: content.validUntil) }
    }
  }

  private func reportDelivery() {
    let confirmed = sentCount
    let isNew = delivery.withLock { delivery in
      defer { delivery.confirmed = confirmed }
      return delivery.confirmed != confirmed
    }
    if isNew { tellOwner { $0.channelDidDeliver() } }
  }

  private func schedule(_ deadline: ContinuousClock.Instant?) {
    if case .ended = stage { return }
    guard let deadline, timer?.deadline != deadline else { return }
    timer?.cancel()
    timer = (
      deadline,
      clock.schedule(deadline, queue) { [weak self] in self?.timeDidPass() }
    )
  }

  private func timeDidPass() {
    timer = nil
    if case .handshake = stage { return fail(.timedOut) }
    proceed { secure throws(SecureChannelFailure) in try secure.advance() }
  }

  private func fail(_ failure: SecureChannelFailure? = nil) {
    if case .ended = stage { return }
    if let failure {
      Log.remote.notice("connection closed: \(String(describing: failure), privacy: .public)")
    }
    end()
    reportHandshake(nil)
    tellOwner { $0.channelDidClose() }
  }

  private func end() {
    stage = .ended
    timer?.cancel()
    timer = nil
    socket.close()
  }

  private func reportHandshake(_ session: SecureSession?) {
    guard let report = didFinishHandshake else { return }
    didFinishHandshake = nil
    DispatchQueue.main.async { MainActor.assumeIsolated { report(session) } }
  }

  private func tellOwner(_ event: @escaping (any ControlChannelOwner) -> Void) {
    guard let owner else { return }
    owner.queue.async { owner.value.map(event) }
  }
}
