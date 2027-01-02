import Foundation
import OrbeRemoteWire

extension RemoteAccess {
  static let visitorLimit = 16

  // 承認を待つ接続は、利用者が選ぶまで続くので数えない。
  var hasRoomForVisitor: Bool {
    let pendingCount = offer?.pending?.visitor == nil ? 0 : 1
    return visitorCount.withLock { $0 } - pendingCount < Self.visitorLimit
  }

  // 呼ぶ前に、visitorCount に数えておく。
  func welcome(_ transport: any ByteChannel, on queue: DispatchQueue) {
    guard let macKey = contents?.macKey else {
      visitorCount.withLock { $0 -= 1 }
      nonisolated(unsafe) let transport = transport
      queue.async { transport.close() }
      return
    }
    let channel = RemoteChannel(
      over: transport, on: queue, macKey: macKey,
      expecting: { [expectedPeers] in expectedPeers.peer(for: $0) },
      recording: { [weak self, expectedPeers] id, outcome in
        guard expectedPeers.record(outcome, of: id) else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
      }, clock: remoteClock)
    let visitor = RemoteVisitor(channel: channel, access: self)
    visitors.append(visitor)
    visitor.start(clock)
  }

  func didLeave(_ visitor: RemoteVisitor) {
    guard let index = visitors.firstIndex(where: { $0 === visitor }) else { return }
    visitors.remove(at: index)
    visitorCount.withLock { $0 -= 1 }
    entrance?.update(for: allowedSecrets)
    guard offer?.pending?.visitor === visitor else { return }
    updateOffer { $0.lose(visitor) }
    notify()
  }

  func awaits(_ session: SecureSession) -> Bool {
    if session.linkSecret != nil {
      return validOffer?.secret.registrationId == session.registrationId
    }
    return device(of: session) != nil || isPending(session)
  }

  func greet(_ visitor: RemoteVisitor, _ session: SecureSession) -> Bool {
    if let device = device(of: session) {
      for other in visitors
      where other !== visitor && other.session?.registrationId == session.registrationId {
        other.end()
      }
      admit(visitor, as: device)
      return true
    }
    guard isPending(session) else { return false }
    offer?.pending?.visitor?.end()
    updateOffer { $0.reconnect(visitor) }
    notify()
    return true
  }

  func admit(_ visitor: RemoteVisitor, as device: RegisteredDevice) {
    guard let macId = contents?.macId, let endpoint else { return visitor.end() }
    visitor.channel.accept()
    server.attach(
      visitor.channel,
      of: RemoteCaller(
        deviceKey: device.deviceKey, registrationId: device.linkSecret.registrationId,
        validUntil: remoteClock.now))
    visitor.reply(
      HelloReply(
        macId: macId, macName: identity.name(), endpoint: endpoint.text,
        orbeVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
          as? String ?? "dev",
        verbs: ControlServer.deviceVerbNames, now: RemoteTimestamp(date())))
    visitor.leave()
    update(device.deviceKey) { $0.lastConnectedAt = RemoteTimestamp(date()) }
  }

  func disconnect(_ deviceKey: Data, except kept: Connection? = nil) {
    server.disconnect(deviceKey: deviceKey, except: kept)
    for visitor in visitors {
      if let session = visitor.session, session.linkSecret == nil, !awaits(session) {
        visitor.end()
      }
    }
  }

  func disconnectAll() {
    server.disconnectDevices()
    visitors.forEach { $0.end() }
  }

  private func device(of session: SecureSession) -> RegisteredDevice? {
    device(session.peerKey.compressedRepresentation, registeredAs: session.registrationId)
  }

  private func isPending(_ session: SecureSession) -> Bool {
    guard let candidate = validOffer?.pending?.candidate else { return false }
    return candidate.deviceKey == session.peerKey
      && candidate.linkSecret.registrationId == session.registrationId
  }
}
