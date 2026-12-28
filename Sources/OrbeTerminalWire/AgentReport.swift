import Foundation
import OrbeTerminalCore

// 更新の前に書かれた報告を、更新の後の Orbe が読むので、公開した後は、項目を足すことしかできない。
public struct AgentReport: Equatable, Sendable {
  public static let sizeLimit = 1024 * 1024

  public var terminal: TerminalID
  public var agent: String
  public var state: String
  public var sessionId: String?
  public var message: String?
  public var messageSource: String?
  public var reason: String?
  public var reportedAt: Date?

  public init(
    terminal: TerminalID, agent: String, state: String, sessionId: String?, message: String?,
    messageSource: String?, reason: String?, reportedAt: Date?
  ) {
    self.terminal = terminal
    self.agent = agent
    self.state = state
    self.sessionId = sessionId
    self.message = message
    self.messageSource = messageSource
    self.reason = reason
    self.reportedAt = reportedAt
  }

  public init?(_ bytes: Data) {
    guard let content = WireJSON.decode(WireAgentReport.self, from: Array(bytes)) else {
      return nil
    }
    self = content.value
  }

  public var bytes: Data { Data(WireJSON.encode(WireAgentReport(value: self))) }

  // 端末ホストは宛先だけを読む。ほかの項目が読めない報告も、中身を変えずに画面側へ渡す。
  public static func terminal(in bytes: Data) -> TerminalID? {
    WireJSON.decode(WireReportDestination.self, from: Array(bytes)).map { TerminalID($0.terminal) }
  }
}

private struct WireReportDestination: Decodable {
  var terminal: Int
}

private struct WireAgentReport: Codable {
  var value: AgentReport

  private enum CodingKeys: CodingKey {
    case terminal, agent, state, sessionId, message, messageSource, reason, reportedAt
  }

  init(value: AgentReport) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let reportedAt: Double? = content.value(.reportedAt, or: nil)
    value = AgentReport(
      terminal: TerminalID(try content.decode(Int.self, forKey: .terminal)),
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
    try content.encode(value.agent, forKey: .agent)
    try content.encode(value.state, forKey: .state)
    try content.encodeIfPresent(value.sessionId, forKey: .sessionId)
    try content.encodeIfPresent(value.message, forKey: .message)
    try content.encodeIfPresent(value.messageSource, forKey: .messageSource)
    try content.encodeIfPresent(value.reason, forKey: .reason)
    try content.encodeIfPresent(value.reportedAt?.timeIntervalSince1970, forKey: .reportedAt)
  }
}
