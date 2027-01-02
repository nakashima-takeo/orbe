enum Failure: Error, Hashable, Sendable {
  enum Undelivered: Hashable, Sendable {
    case closed, agentEnded, macOnly
  }

  case unreachable(Mac.Obstacle)
  case noResponse
  case unlisted
  case unconfirmed
  case beingSent
  case undelivered(Undelivered)
  case unavailable
  case invalid
  case refused(reason: String)

  var hasResult: Bool {
    switch self {
    case .unreachable, .noResponse, .unlisted: false
    case .unconfirmed, .beingSent, .undelivered, .unavailable, .invalid, .refused: true
    }
  }
}
