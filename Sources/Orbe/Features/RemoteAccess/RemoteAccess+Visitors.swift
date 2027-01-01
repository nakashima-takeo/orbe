import Darwin
import Foundation
import OrbeRemoteWire

extension RemoteAccess {
  private static let visitorLimit = 16

  func accept(from listener: RemoteListener) {
    listener.start(from: peers) { [weak self, weak listener, visitorCount] descriptor in
      let hasRoom = visitorCount.withLock { count in
        guard count < Self.visitorLimit else { return false }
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
          self.welcome(descriptor)
        }
      }
    }
  }

  private func welcome(_ descriptor: Int32) {
    guard let macKey = contents?.macKey,
      let channel = RemoteChannel(
        fd: descriptor, macKey: macKey,
        expecting: { [expectedPeers] in expectedPeers.peer(for: $0) }, clock: remoteClock)
    else {
      visitorCount.withLock { $0 -= 1 }
      return
    }
    let visitor = RemoteVisitor(channel: channel, access: self)
    visitors.append(visitor)
    visitor.start(clock)
  }

  func didLeave(_ visitor: RemoteVisitor) {
    guard let index = visitors.firstIndex(where: { $0 === visitor }) else { return }
    visitors.remove(at: index)
    visitorCount.withLock { $0 -= 1 }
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
      admit(visitor, as: device.deviceKey)
      return true
    }
    guard isPending(session) else { return false }
    offer?.pending?.visitor?.end()
    updateOffer { $0.reconnect(visitor) }
    notify()
    return true
  }

  func admit(_ visitor: RemoteVisitor, as deviceKey: Data) {
    guard let macId = contents?.macId, let endpoint else { return visitor.end() }
    visitor.channel.accept()
    server.attach(
      visitor.channel, of: RemoteCaller(deviceKey: deviceKey, validUntil: remoteClock.now))
    visitor.reply(
      HelloReply(
        macId: macId, macName: identity.name(), endpoint: endpoint,
        orbeVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
          as? String ?? "dev",
        verbs: ControlServer.deviceVerbNames, now: RemoteTimestamp(date())))
    visitor.leave()
    update(deviceKey) { $0.lastConnectedAt = RemoteTimestamp(date()) }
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
    guard isEnabled else { return nil }
    return devices.first { device in
      device.deviceKey == session.peerKey.compressedRepresentation
        && device.linkSecret.registrationId == session.registrationId
    }
  }

  private func isPending(_ session: SecureSession) -> Bool {
    guard let candidate = validOffer?.pending?.candidate else { return false }
    return candidate.deviceKey == session.peerKey
      && candidate.linkSecret.registrationId == session.registrationId
  }
}
