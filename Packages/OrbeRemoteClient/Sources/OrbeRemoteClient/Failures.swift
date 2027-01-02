import OrbeRemoteWire

public enum UnreachableReason: Error, Equatable, Sendable {
  case noNetwork
  case relayUnreachable
  case relayLimit
  case macAbsent
  case noTailnet
  case macUnreachable
  case noResponse
  case notRegistered
  case orbeOutdated
}

public enum RequestFailure: Error, Equatable, Sendable {
  case unreachable(UnreachableReason, wasSent: Bool)
  case notFound
  case unavailable(message: String)
  case refused(code: Int, message: String)
  case unreadableReply
  case cancelled

  init(_ failure: MacConnection.CallFailure) {
    switch failure {
    case .refused(-32004, _): self = .notFound
    case .refused(-32000, let message): self = .unavailable(message: message)
    case .refused(let code, let message): self = .refused(code: code, message: message)
    case .unreadable: self = .unreadableReply
    case .lost: self = .unreachable(.noResponse, wasSent: true)
    }
  }
}

public enum RegistrationFailure: Error, Equatable, Sendable {
  case unreachable(UnreachableReason)
  case infoMismatch
  case endpointNotChanged
  case expired
  case used
  case declined
  case rejected
  case notSaved
  case notSavedOnDevice
  case refused(code: Int, message: String)
  case cancelled

  init(_ failure: MacConnection.CallFailure, hasExpired: Bool) {
    switch failure {
    case .refused(RemoteErrorCode.registrationExpired.rawValue, _): self = .expired
    case .refused(RemoteErrorCode.registrationUsed.rawValue, _): self = .used
    case .refused(RemoteErrorCode.registrationDeclined.rawValue, _): self = .declined
    case .refused(-32000, _): self = .notSaved
    case .refused(let code, let message): self = .refused(code: code, message: message)
    case .unreadable, .lost: self.init(.noResponse, hasExpired: hasExpired)
    }
  }

  init(_ reason: UnreachableReason, hasExpired: Bool) {
    self = hasExpired || reason == .notRegistered ? .expired : .unreachable(reason)
  }
}
