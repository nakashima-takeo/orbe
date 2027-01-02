import Foundation
import OrbeRemoteWire

extension RemoteAccess {
  enum Registration {
    case preparing(RegistrationPreparation)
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

  var isRegistering: Bool {
    switch registration {
    case .preparing: true
    case .offered(let offer): offer.isValid(at: clock.now())
    case .registered, .ended, nil: false
    }
  }

  // 失敗が続いて外した登録は含めない。番号を出す前に切れたデバイスも、つなぎ直せるようにする。
  var allowedSecrets: [RegistrationSecret] {
    var secrets = devices.map(\.linkSecret)
    switch registration {
    case .preparing(let preparation): secrets.append(preparation.secret)
    case .offered(let offer):
      secrets.append(offer.secret)
      if let pending = offer.pending { secrets.append(pending.linkSecret) }
    case .registered, .ended, nil: break
    }
    return secrets.filter { !expectedPeers.isSuspended($0.registrationId) }
  }

  // 期限は、つながる用意ができた時から数える。それまでの登録の情報は、誰にも渡らない。
  func advancePreparation() {
    guard case .preparing(var preparation) = registration, let entrance else { return }
    guard entrance.isReady else {
      guard preparation.waitingSince == nil else { return }
      preparation.waitingSince = clock.now()
      registration = .preparing(preparation)
      return
    }
    let offer = RegistrationOffer(preparation.secret, date: date(), now: clock.now())
    registration = .offered(offer)
    cancelExpiry = clock.schedule(offer.deadline, .main) { [weak self] in
      MainActor.assumeIsolated {
        self?.endOffer(with: .ended(.expired), answering: ControlError(.registrationExpired))
        self?.refresh()
      }
    }
  }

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
    if next == nil { chosenRoute = nil }
  }

  func updateOffer(_ change: (inout RegistrationOffer) -> Void) {
    guard var offer else { return }
    change(&offer)
    registration = .offered(offer)
    entrance?.update(for: allowedSecrets)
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
      RegistrationReply(nonce: pending.confirmation.nonce, macId: macId, endpoint: endpoint.text))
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
    let device = RegisteredDevice(
      name: pending.name, deviceKey: deviceKey, linkSecret: candidate.linkSecret,
      registeredAt: RemoteTimestamp(date()),
      push: devices.first { $0.deviceKey == deviceKey }?.push)
    let route = route
    do {
      try commit { contents in
        contents.route = route
        contents.devices.removeAll { $0.deviceKey == deviceKey }
        contents.devices.append(device)
      }
    } catch {
      updateOffer { $0.failToSave(error.localizedDescription) }
      pending.visitor?.refuse(Self.notSaved(error))
      notify()
      return
    }
    disconnect(deviceKey)
    closeOffer(.registered(candidate, usedId: offer.secret.registrationId))
    if let visitor = pending.visitor { admit(visitor, as: device) }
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
