import Foundation

public struct SessionEvent: Codable, Equatable {
  public enum CloseOrigin: String, Codable {
    case agent, gesture, process, controlAPI, unresolved
  }

  public enum Kind: Equatable {
    case opened
    case closed(origin: CloseOrigin, reason: String?, title: String?)
  }

  public struct Workspace: Codable, Equatable {
    public let name: String
    public let rootPath: String

    public init(name: String, rootPath: String) {
      self.name = name
      self.rootPath = rootPath
    }
  }

  public struct Agent: Equatable {
    public let command: String
    public let sessionId: String

    public init?(command: String, sessionId: String) {
      guard AgentSessionId.isSafe(sessionId) else { return nil }
      self.command = command
      self.sessionId = sessionId
    }
  }

  public let ts: Date
  public let kind: Kind
  public let workspace: Workspace
  public let cwd: String
  public let agent: Agent

  public init(ts: Date, kind: Kind, workspace: Workspace, cwd: String, agent: Agent) {
    self.ts = Self.parseISO8601(Self.iso8601(ts)) ?? ts
    self.kind = Self.normalized(kind)
    self.workspace = workspace
    self.cwd = cwd
    self.agent = agent
  }

  public var sessionId: String { agent.sessionId }

  public var closeOrigin: CloseOrigin? {
    if case .closed(let origin, _, _) = kind { return origin }
    return nil
  }

  public var closeReason: String? {
    if case .closed(_, let reason, _) = kind { return reason }
    return nil
  }

  public var closeTitle: String? {
    if case .closed(_, _, let title) = kind { return title }
    return nil
  }

  private static func normalized(_ kind: Kind) -> Kind {
    switch kind {
    case .opened:
      return .opened
    case .closed(let origin, let reason, let title):
      return .closed(origin: origin, reason: nonEmpty(reason), title: nonEmpty(title))
    }
  }

  private static func nonEmpty(_ s: String?) -> String? {
    s.flatMap { $0.isEmpty ? nil : $0 }
  }

  private enum CodingKeys: String, CodingKey {
    case ts, event, workspace, cwd, agent, origin, reason, title
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let raw = try c.decode(String.self, forKey: .ts)
    guard let ts = Self.parseISO8601(raw) else {
      throw DecodingError.dataCorruptedError(
        forKey: .ts, in: c, debugDescription: "not ISO 8601: \(raw)")
    }
    self.ts = ts
    workspace = try c.decode(Workspace.self, forKey: .workspace)
    cwd = try c.decode(String.self, forKey: .cwd)
    agent = try c.decode(Agent.self, forKey: .agent)
    switch try c.decode(String.self, forKey: .event) {
    case "opened":
      guard !c.contains(.origin), !c.contains(.reason), !c.contains(.title) else {
        throw DecodingError.dataCorruptedError(
          forKey: .event, in: c, debugDescription: "opened carries origin/reason/title")
      }
      kind = .opened
    case "closed":
      kind = Self.normalized(
        .closed(
          origin: try c.decode(CloseOrigin.self, forKey: .origin),
          reason: try c.decodeIfPresent(String.self, forKey: .reason),
          title: try c.decodeIfPresent(String.self, forKey: .title)))
    case let other:
      throw DecodingError.dataCorruptedError(
        forKey: .event, in: c, debugDescription: "unknown event: \(other)")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(Self.iso8601(ts), forKey: .ts)
    try c.encode(workspace, forKey: .workspace)
    try c.encode(cwd, forKey: .cwd)
    try c.encode(agent, forKey: .agent)
    switch kind {
    case .opened:
      try c.encode("opened", forKey: .event)
    case .closed(let origin, let reason, let title):
      try c.encode("closed", forKey: .event)
      try c.encode(origin, forKey: .origin)
      try c.encodeIfPresent(reason, forKey: .reason)
      try c.encodeIfPresent(title, forKey: .title)
    }
  }

  private static let fractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = TimeZone(secondsFromGMT: 0)
    return f
  }()

  private static let whole: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    f.timeZone = TimeZone(secondsFromGMT: 0)
    return f
  }()

  public static func iso8601(_ date: Date) -> String {
    fractional.string(from: date)
  }

  public static func parseISO8601(_ s: String) -> Date? {
    fractional.date(from: s) ?? whole.date(from: s)
  }
}

extension SessionEvent.Agent: Codable {
  private enum CodingKeys: String, CodingKey {
    case command, sessionId
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let command = try c.decode(String.self, forKey: .command)
    let sessionId = try c.decode(String.self, forKey: .sessionId)
    guard AgentSessionId.isSafe(sessionId) else {
      throw DecodingError.dataCorruptedError(
        forKey: .sessionId, in: c, debugDescription: "unsafe sessionId: \(sessionId)")
    }
    self.command = command
    self.sessionId = sessionId
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(command, forKey: .command)
    try c.encode(sessionId, forKey: .sessionId)
  }
}
