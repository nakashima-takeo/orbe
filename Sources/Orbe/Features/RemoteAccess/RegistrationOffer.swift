import Foundation
import OrbeRemoteWire

// 登録の情報を出す前の状態。つながる用意ができるまで続く。
struct RegistrationPreparation {
  let secret = RegistrationSecret()
  // 接続を始めた時刻。中継を設置している間は無い。
  var waitingSince: TimerClock.Instant?
}

struct RegistrationOffer {
  static let lifetime: TimeInterval = 5 * 60
  private static let nonceLimit = 3

  let secret: RegistrationSecret
  let startedAt: Date
  let deadline: TimerClock.Instant
  private(set) var pending: PendingRegistration?
  private(set) var saveFailure: String?
  // 相手は乱数を受け取った時に番号を計算できるので、番号を出した回数ではなく、渡した回数を数える。
  private var nonceCount = 0
  // 番号を出した後は、ほかのデバイスと入れ替われない。
  private var reservedKey: PeerPublicKey?

  init(_ secret: RegistrationSecret, date: Date, now: TimerClock.Instant) {
    self.secret = secret
    startedAt = date
    deadline = now + Self.lifetime
  }

  var expiresAt: RemoteTimestamp { RemoteTimestamp(startedAt + Self.lifetime) }

  var hasNonceLeft: Bool { nonceCount < Self.nonceLimit }

  func isValid(at now: TimerClock.Instant) -> Bool { now < deadline }

  func isTaken(from key: PeerPublicKey) -> Bool {
    guard let holder = reservedKey ?? pending?.deviceKey else { return false }
    return holder != key
  }

  mutating func begin(_ registration: PendingRegistration) {
    nonceCount += 1
    pending = registration
    saveFailure = nil
  }

  mutating func confirm(_ code: ConfirmationCode) {
    pending?.confirm(code)
    reservedKey = pending?.deviceKey
  }

  mutating func reconnect(_ visitor: RemoteVisitor) { pending?.visitor = visitor }

  mutating func lose(_ visitor: RemoteVisitor) {
    guard let pending, pending.visitor === visitor else { return }
    if pending.candidate == nil { self.pending = nil } else { self.pending?.visitor = nil }
  }

  mutating func failToSave(_ reason: String) {
    pending = nil
    saveFailure = reason
  }
}
