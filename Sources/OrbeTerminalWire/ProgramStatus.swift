// 会話全体の通知だけを表す。id のある通知（会話の一部）は、別の種類の報告にする。
public struct ProgramStatus: Equatable, Sendable {
  public enum State: String, Codable, Sendable {
    case idle, working, done, blocked, error, clear
  }

  public enum Kind: String, Codable, Sendable {
    case permission, question, auth
  }

  public var state: State
  public var kind: Kind?
  public var app: String?
  public var message: String?

  public init(state: State, kind: Kind? = nil, app: String? = nil, message: String? = nil) {
    self.state = state
    self.kind = kind
    self.app = app
    self.message = message
  }
}
