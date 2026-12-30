import Foundation
import OrbeTerminalCore

// 更新の前に書かれた報告を、更新の後の Orbe が読むので、公開した後は、項目を足すことしかできない。
public struct AgentHookReport: Equatable, Sendable {
  public struct Header: Equatable, Sendable {
    public var terminal: TerminalID
    public var shellId: String?
    public var state: String?
  }

  public static let sizeLimit = 1024 * 1024
  public static let shellIdVariable = "ORBE_SHELL_ID"
  public static let clearedState = "clear"

  public var terminal: TerminalID
  // 端末の番号は、開き直したシェルも使う。どのシェルから出た報告かは、この値で見分ける。
  public var shellId: String?
  public var agent: String
  public var state: String
  public var sessionId: String?
  public var message: String?
  public var messageSource: String?
  public var reason: String?
  public var reportedAt: Date?

  public init(
    terminal: TerminalID, shellId: String?, agent: String, state: String, sessionId: String?,
    message: String?, messageSource: String?, reason: String?, reportedAt: Date?
  ) {
    self.terminal = terminal
    self.shellId = shellId
    self.agent = agent
    self.state = state
    self.sessionId = sessionId
    self.message = message
    self.messageSource = messageSource
    self.reason = reason
    self.reportedAt = reportedAt
  }

  public init?(_ bytes: Data) {
    guard let content = WireJSON.decode(WireAgentHookReport.self, from: Array(bytes)) else {
      return nil
    }
    self = content.value
  }

  public var bytes: Data { Data(WireJSON.encode(WireAgentHookReport(value: self))) }

  // 端末ホストは、受け取るかどうかを決める項目だけを読む。ほかの項目が読めない報告も、中身を変えずに画面側へ渡す。
  public static func header(in bytes: Data) -> Header? {
    WireJSON.decode(WireReportHeader.self, from: Array(bytes))?.value
  }
}

private struct WireReportHeader: Decodable {
  private enum CodingKeys: CodingKey {
    case terminal, shellId, state
  }

  let value: AgentHookReport.Header

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    value = AgentHookReport.Header(
      terminal: TerminalID(try content.decode(Int.self, forKey: .terminal)),
      shellId: content.value(.shellId, or: nil), state: content.value(.state, or: nil))
  }
}

private struct WireAgentHookReport: Codable {
  var value: AgentHookReport

  private enum CodingKeys: CodingKey {
    case terminal, shellId, agent, state, sessionId, message, messageSource, reason, reportedAt
  }

  init(value: AgentHookReport) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let reportedAt: Double? = content.value(.reportedAt, or: nil)
    value = AgentHookReport(
      terminal: TerminalID(try content.decode(Int.self, forKey: .terminal)),
      shellId: content.value(.shellId, or: nil),
      agent: try content.decode(String.self, forKey: .agent),
      state: try content.decode(String.self, forKey: .state),
      sessionId: content.value(.sessionId, or: nil), message: content.value(.message, or: nil),
      messageSource: content.value(.messageSource, or: nil),
      reason: content.value(.reason, or: nil),
      reportedAt: reportedAt.map(Date.init(timeIntervalSince1970:)))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.terminal.rawValue, forKey: .terminal)
    try content.encodeIfPresent(value.shellId, forKey: .shellId)
    try content.encode(value.agent, forKey: .agent)
    try content.encode(value.state, forKey: .state)
    try content.encodeIfPresent(value.sessionId, forKey: .sessionId)
    try content.encodeIfPresent(value.message, forKey: .message)
    try content.encodeIfPresent(value.messageSource, forKey: .messageSource)
    try content.encodeIfPresent(value.reason, forKey: .reason)
    try content.encodeIfPresent(value.reportedAt?.timeIntervalSince1970, forKey: .reportedAt)
  }
}
