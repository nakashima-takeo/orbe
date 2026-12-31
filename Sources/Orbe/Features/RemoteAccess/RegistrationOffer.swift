import Foundation
import OrbeRemoteWire

struct RegistrationOffer {
  static let lifetime: TimeInterval = 5 * 60

  let macKey = MacSigningKey()
  let secret = Data.remoteNonce()
  let startedAt: Date
  let deadline: TimerClock.Instant

  init(date: Date, now: TimerClock.Instant) {
    startedAt = date
    deadline = now + Self.lifetime
  }

  var expiresAt: RemoteTimestamp { RemoteTimestamp(startedAt + Self.lifetime) }

  func isValid(at now: TimerClock.Instant) -> Bool { now < deadline }

  func accepts(_ request: RegistrationRequest, macId: UUID, at now: TimerClock.Instant) -> Bool {
    isValid(at: now) && request.macKey == macKey.publicKey
      && request.isValid(macId: macId, secret: secret)
  }
}
