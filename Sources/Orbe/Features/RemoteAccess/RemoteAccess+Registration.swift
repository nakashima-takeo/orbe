import Foundation
import OrbeRemoteWire

extension RemoteAccess {
  enum Registration {
    case offered(RegistrationOffer)
    case registered(PendingRegistration.Candidate, usedId: Data)
    case ended(RegistrationEnd)
  }

  enum RegistrationEnd: Equatable {
    case expired
    case declined
    case triedTooOften
    case keyFailed(String)
  }

  private static let nameLengths = 1...64

  var offer: RegistrationOffer? {
    guard case .offered(let offer) = registration else { return nil }
    return offer
  }

  var newDevice: RegisteredDevice? {
    guard case .registered(let candidate, _) = registration else { return nil }
    return devices.first { $0.linkSecret == candidate.linkSecret }
  }

  var validOffer: RegistrationOffer? { offer.flatMap { $0.isValid(at: clock.now()) ? $0 : nil } }

  func closeRegistration() {
    guard registration != nil else { return }
    endOffer(with: nil, answering: ControlError(.registrationExpired))
    refresh()
  }

  func endOffer(with next: Registration?, answering error: ControlError) {
    let waiting = offer?.pending?.visitor
    closeOffer(next)
    waiting?.refuse(error)
  }

  func closeOffer(_ next: Registration?) {
    cancelExpiry()
    cancelExpiry = {}
    registration = next
  }

  func updateOffer(_ change: (inout RegistrationOffer) -> Void) {
    guard var offer else { return }
    change(&offer)
    registration = .offered(offer)
  }

  func register(
    _ request: RegistrationRequest, from visitor: RemoteVisitor, _ session: SecureSession
  ) throws(ControlError) -> Bool {
    let name = TextSanitizer.sanitizeTitle(request.name, limit: .max)
    guard Self.nameLengths.contains(name.count) else { throw Self.invalid("name") }
    guard let offer = validOffer, offer.secret.registrationId == session.registrationId else {
      throw ControlError(isUsed(session) ? .registrationUsed : .registrationExpired)
    }
    guard !offer.isTaken(from: session.peerKey) else { throw ControlError(.registrationUsed) }
    guard let macId = contents?.macId, let endpoint,
      let pending = PendingRegistration(
        name: name, commit: request.commit, from: visitor, session)
    else { return false }
    guard offer.hasNonceLeft else {
      endOffer(with: .ended(.triedTooOften), answering: ControlError(.registrationExpired))
      refresh()
      throw ControlError(.registrationExpired)
    }
    offer.pending?.visitor?.end()
    updateOffer { $0.begin(pending) }
    visitor.reply(
      RegistrationReply(nonce: pending.confirmation.nonce, macId: macId, endpoint: endpoint))
    notify()
    return true
  }

  func confirm(_ nonce: Data, from visitor: RemoteVisitor) throws(ControlError) -> Bool {
    guard let offer = validOffer else { throw ControlError(.registrationExpired) }
    guard let pending = offer.pending, pending.visitor === visitor,
      let code = pending.confirmation.code(revealing: nonce)
    else { return false }
    updateOffer { $0.confirm(code) }
    notify()
    return true
  }

  func approve(_ candidate: PendingRegistration.Candidate) {
    guard let offer = validOffer, let pending = offer.pending, pending.candidate == candidate
    else { return }
    let deviceKey = candidate.deviceKey.compressedRepresentation
    do {
      try commit { contents in
        let push = contents.devices.first { $0.deviceKey == deviceKey }?.push
        contents.devices.removeAll { $0.deviceKey == deviceKey }
        contents.devices.append(
          RegisteredDevice(
            name: pending.name, deviceKey: deviceKey, linkSecret: candidate.linkSecret,
            registeredAt: RemoteTimestamp(date()), push: push))
      }
    } catch {
      updateOffer { $0.failToSave(error.localizedDescription) }
      pending.visitor?.refuse(Self.notSaved(error))
      notify()
      return
    }
    disconnect(deviceKey)
    closeOffer(.registered(candidate, usedId: offer.secret.registrationId))
    if let visitor = pending.visitor { admit(visitor, as: deviceKey) }
    refresh()
  }

  func decline(_ candidate: PendingRegistration.Candidate) {
    guard offer?.pending?.candidate == candidate else { return }
    endOffer(with: .ended(.declined), answering: ControlError(.registrationDeclined))
    refresh()
  }

  private func isUsed(_ session: SecureSession) -> Bool {
    guard case .registered(let candidate, let usedId) = registration else { return false }
    return usedId == session.registrationId && candidate.deviceKey != session.peerKey
  }

  static let notAccepted = ControlError(code: -32000, message: "device not accepted")

  static func invalid(_ key: String) -> ControlError {
    ControlError(code: -32602, message: "invalid \(key)")
  }

  static func notSaved(_ error: any Error) -> ControlError {
    ControlError(code: -32000, message: "cannot save: \(error.localizedDescription)")
  }
}
