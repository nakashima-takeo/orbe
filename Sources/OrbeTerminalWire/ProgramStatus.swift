public struct ProgramStatus: Equatable, Sendable {
  public enum State: String, Sendable {
    case idle, working, done, blocked, error, clear
  }

  public enum Kind: String, Sendable {
    case permission, question, auth
  }

  public var state: State
  public var kind: Kind?
  public var id: String?
  public var app: String?
  public var message: String?

  public init(
    state: State, kind: Kind? = nil, id: String? = nil, app: String? = nil, message: String? = nil
  ) {
    self.state = state
    self.kind = kind
    self.id = id
    self.app = app
    self.message = message
  }
}
