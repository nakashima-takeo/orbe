import Foundation
import OrbeRemoteWire

struct PendingRegistration {
  struct Candidate: Equatable {
    let code: ConfirmationCode
    let deviceKey: PeerPublicKey
    let linkSecret: RegistrationSecret
  }

  let name: String
  let deviceKey: PeerPublicKey
  let confirmation: MacConfirmation
  private let linkSecret: RegistrationSecret
  private(set) var candidate: Candidate?
  // 番号を出した後は、接続が切れて nil になっても、承認を待ち続ける。
  var visitor: RemoteVisitor?

  init?(name: String, commit: Data, from visitor: RemoteVisitor, _ session: SecureSession) {
    guard let confirmation = MacConfirmation(session, commit: commit),
      let linkSecret = session.linkSecret
    else { return nil }
    self.name = name
    self.confirmation = confirmation
    self.linkSecret = linkSecret
    self.visitor = visitor
    deviceKey = session.peerKey
  }

  mutating func confirm(_ code: ConfirmationCode) {
    candidate = Candidate(code: code, deviceKey: deviceKey, linkSecret: linkSecret)
  }
}

extension PendingRegistration.Candidate: SecretHolding {}
