import Foundation
import OrbeRemoteWire
import os

// 鍵交換はメインスレッドの外で進むので、つないでよい相手のコピーを渡す。
final class ExpectedPeers: Sendable {
  private struct Known {
    let peer: ExpectedPeer
    let deadline: TimerClock.Instant?
  }

  private struct State {
    var known: [Data: Known] = [:]
    var failures = HandshakeFailures()
  }

  private let clock: TimerClock
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(clock: TimerClock) {
    self.clock = clock
  }

  var nextResumption: TimerClock.Instant? {
    state.withLock { $0.failures.nextResumption(after: clock.now()) }
  }

  func peer(for registrationId: Data) -> ExpectedPeer? {
    let now = clock.now()
    return state.withLock { state in
      guard let found = state.known[registrationId],
        !state.failures.isSuspended(registrationId, at: now)
      else { return nil }
      if let deadline = found.deadline, now >= deadline { return nil }
      return found.peer
    }
  }

  func isSuspended(_ registrationId: Data) -> Bool {
    state.withLock { $0.failures.isSuspended(registrationId, at: clock.now()) }
  }

  func hasRepeatedFailures(_ registrationId: Data) -> Bool {
    state.withLock { $0.failures.areRepeated(registrationId) }
  }

  func record(_ outcome: RemoteChannel.HandshakeOutcome, of registrationId: Data) -> Bool {
    state.withLock { state in
      guard state.known[registrationId] != nil else { return false }
      return state.failures.add(outcome, of: registrationId, at: clock.now())
    }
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
    state.withLock {
      $0.known = known
      $0.failures.forgetAll(except: known.keys)
    }
  }
}
