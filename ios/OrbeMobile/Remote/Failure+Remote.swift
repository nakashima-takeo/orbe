import OrbeRemoteClient
import OrbeRemoteWire

extension Failure {
  init(_ failure: RequestFailure) {
    self =
      switch failure {
      case .unreachable(let reason, wasSent: false): .unreachable(Mac.Obstacle(reason))
      case .unreachable(_, wasSent: true), .cancelled: .noResponse
      case .unreadableReply: .unconfirmed
      case .notFound, .unavailable: .unavailable
      case .refused: .invalid
      }
  }

  init(reason: String?) { self = reason.map { .refused(reason: $0) } ?? .unavailable }
}

extension Receipt {
  init(_ outcome: RemoteAnswerOutcome) throws(Failure) {
    switch outcome.outcome {
    case "accepted": self = .accepted
    case "already_answered": self = .alreadyAnswered
    default:
      switch outcome.reason.flatMap(RemoteAnswerOutcome.UndeliveredReason.init) {
      case .closed: throw .undelivered(.closed)
      case .agentEnded: throw .undelivered(.agentEnded)
      case .macOnly: throw .undelivered(.macOnly)
      case .notFound, nil: throw .unconfirmed
      }
    }
  }
}

extension Registration.Failure {
  init(_ failure: RegistrationFailure) {
    self =
      switch failure {
      case .unreachable(let reason): .unreachable(Mac.Obstacle(reason))
      case .infoMismatch: .infoMismatch
      case .endpointNotChanged: .endpointNotChanged
      case .expired: .expired
      case .used: .used
      case .declined: .declined
      case .rejected: .rejected
      case .notSaved: .notSavedOnMac
      case .notSavedOnDevice: .notSavedOnPhone
      case .refused: .refused
      case .cancelled: .cancelled
      }
  }
}
