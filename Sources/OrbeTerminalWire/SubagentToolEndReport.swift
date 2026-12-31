import Foundation
import OrbeTerminalCore

// サブエージェントが、1 度に始めたツールをすべて終えた報告。
// 更新の前に書かれた報告を、更新の後の Orbe が読むので、公開した後は、項目を足すことしかできない。
public struct SubagentToolEndReport: Equatable, Sendable {
  public var terminal: TerminalID
  public var shellId: String?
  public var subagentId: String
  public var endedAt: Date

  public init(terminal: TerminalID, shellId: String?, subagentId: String, endedAt: Date) {
    self.terminal = terminal
    self.shellId = shellId
    self.subagentId = subagentId
    self.endedAt = endedAt
  }

  public init?(_ bytes: Data) {
    guard let content = WireJSON.decode(WireSubagentToolEndReport.self, from: Array(bytes)) else {
      return nil
    }
    self = content.value
  }

  public var bytes: Data { Data(WireJSON.encode(WireSubagentToolEndReport(value: self))) }
}

private struct WireSubagentToolEndReport: Codable {
  private enum CodingKeys: CodingKey {
    case terminal, shellId, toolEnd
  }

  private struct ToolEnd: Codable {
    let subagentId: String
    let endedAt: Double
  }

  let value: SubagentToolEndReport

  init(value: SubagentToolEndReport) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let end = try content.decode(ToolEnd.self, forKey: .toolEnd)
    value = SubagentToolEndReport(
      terminal: TerminalID(try content.decode(Int.self, forKey: .terminal)),
      shellId: content.value(.shellId, or: nil), subagentId: end.subagentId,
      endedAt: Date(timeIntervalSince1970: end.endedAt))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.terminal.rawValue, forKey: .terminal)
    try content.encodeIfPresent(value.shellId, forKey: .shellId)
    try content.encode(
      ToolEnd(subagentId: value.subagentId, endedAt: value.endedAt.timeIntervalSince1970),
      forKey: .toolEnd)
  }
}
