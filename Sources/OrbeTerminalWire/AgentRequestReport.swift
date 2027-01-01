import Foundation
import OrbeTerminalCore

// 更新の前に起動したフックが書いた報告を、更新の後の Orbe が読むので、公開した後は、項目を足すことしかできない。
public struct AgentRequestReport: Equatable, Sendable {
  public struct Request: Equatable, Sendable {
    public var id: String
    public var sessionId: String
    public var toolName: String
    public var subject: String?
    // 会話を端末から切り離しているときだけ持つ。
    public var background: Background?
    public var isInTmux: Bool
    public var subagentId: String?
    public var raisedAt: Date?

    public init(
      id: String, sessionId: String, toolName: String, subject: String?, background: Background?,
      isInTmux: Bool, subagentId: String?, raisedAt: Date?
    ) {
      self.id = id
      self.sessionId = sessionId
      self.toolName = toolName
      self.subject = subject
      self.background = background
      self.isInTmux = isInTmux
      self.subagentId = subagentId
      self.raisedAt = raisedAt
    }

    public var isSubagent: Bool { subagentId != nil }
  }

  public struct Background: Codable, Equatable, Sendable {
    public var cwd: String

    public init(cwd: String) {
      self.cwd = cwd
    }
  }

  public var terminal: TerminalID
  public var shellId: String?
  public var agent: String
  public var request: Request

  public init(terminal: TerminalID, shellId: String?, agent: String, request: Request) {
    self.terminal = terminal
    self.shellId = shellId
    self.agent = agent
    self.request = request
  }

  public init?(_ bytes: Data) {
    guard let content = WireJSON.decode(WireAgentRequestReport.self, from: Array(bytes)) else {
      return nil
    }
    self = content.value
  }

  public var bytes: Data { Data(WireJSON.encode(WireAgentRequestReport(value: self))) }
}

private struct WireAgentRequestReport: Codable {
  private enum CodingKeys: CodingKey {
    case terminal, shellId, agent, request
  }

  let value: AgentRequestReport

  init(value: AgentRequestReport) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    value = AgentRequestReport(
      terminal: TerminalID(try content.decode(Int.self, forKey: .terminal)),
      shellId: content.value(.shellId, or: nil),
      agent: try content.decode(String.self, forKey: .agent),
      request: try content.decode(AgentRequestReport.Request.self, forKey: .request))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.terminal.rawValue, forKey: .terminal)
    try content.encodeIfPresent(value.shellId, forKey: .shellId)
    try content.encode(value.agent, forKey: .agent)
    try content.encode(value.request, forKey: .request)
  }
}

// 端末ホストに預ける値も、同じ形で書く。
extension AgentRequestReport.Request: Codable {
  private enum CodingKeys: String, CodingKey {
    case id, sessionId, toolName, subject, background, subagentId, raisedAt
    case isInTmux = "tmux"
  }

  public init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    id = try content.decode(String.self, forKey: .id)
    sessionId = try content.decode(String.self, forKey: .sessionId)
    toolName = try content.decode(String.self, forKey: .toolName)
    subject = content.value(.subject, or: nil)
    background = content.value(.background, or: nil)
    isInTmux = content.value(.isInTmux, or: false)
    subagentId = content.value(.subagentId, or: nil)
    let raisedAt: Double? = content.value(.raisedAt, or: nil)
    self.raisedAt = raisedAt.map(Date.init(timeIntervalSince1970:))
  }

  public func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(id, forKey: .id)
    try content.encode(sessionId, forKey: .sessionId)
    try content.encode(toolName, forKey: .toolName)
    try content.encodeIfPresent(subject, forKey: .subject)
    try content.encodeIfPresent(background, forKey: .background)
    if isInTmux { try content.encode(true, forKey: .isInTmux) }
    try content.encodeIfPresent(subagentId, forKey: .subagentId)
    try content.encodeIfPresent(raisedAt?.timeIntervalSince1970, forKey: .raisedAt)
  }
}
