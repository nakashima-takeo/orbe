import Foundation
import OrbeRemoteWire
import os

// 鍵交換はメインスレッドの外で進むので、つないでよい相手のコピーを渡す。
final class ExpectedPeers: Sendable {
  private struct Known {
    let peer: ExpectedPeer
    let deadline: TimerClock.Instant?
  }

  private let clock: TimerClock
  private let known = OSAllocatedUnfairLock<[Data: Known]>(initialState: [:])

  init(clock: TimerClock) {
    self.clock = clock
  }

  func peer(for registrationId: Data) -> ExpectedPeer? {
    guard let found = known.withLock({ $0[registrationId] }) else { return nil }
    if let deadline = found.deadline, clock.now() >= deadline { return nil }
    return found.peer
  }

  func update(_ contents: RemoteAccessFile.Contents?, _ offer: RegistrationOffer?) {
    var known: [Data: Known] = [:]
    if let contents, contents.isEnabled {
      for device in contents.devices {
        guard let key = PeerPublicKey(compressedRepresentation: device.deviceKey) else { continue }
        known[device.linkSecret.registrationId] = Known(
          peer: .device(key, linkSecret: device.linkSecret), deadline: nil)
      }
      if let offer {
        known[offer.secret.registrationId] = Known(
          peer: .anyDevice(registering: offer.secret), deadline: offer.deadline)
      }
      if let offer, let candidate = offer.pending?.candidate {
        known[candidate.linkSecret.registrationId] = Known(
          peer: .device(candidate.deviceKey, linkSecret: candidate.linkSecret),
          deadline: offer.deadline)
      }
    }
    self.known.withLock { $0 = known }
  }
}
