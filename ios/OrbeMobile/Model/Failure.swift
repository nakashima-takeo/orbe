enum Failure: Error, Equatable, Sendable {
  enum Undelivered: Equatable, Sendable {
    case closed, agentEnded, macOnly
  }

  case unreachable(Mac.Obstacle)
  case noResponse
  case unconfirmed
  case undelivered(Undelivered)
  case refused(reason: String? = nil)

  var hasResult: Bool {
    switch self {
    case .unreachable, .noResponse: false
    case .unconfirmed, .undelivered, .refused: true
    }
  }
}
