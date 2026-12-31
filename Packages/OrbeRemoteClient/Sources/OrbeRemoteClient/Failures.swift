public enum UnreachableReason: Error, Equatable, Sendable {
  case noTailnet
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
}

public enum RegistrationFailure: Error, Equatable, Sendable {
  case noTailnet
  case noResponse
  case expired
  case used
  case notSaved
  case refused(code: Int, message: String)
}
