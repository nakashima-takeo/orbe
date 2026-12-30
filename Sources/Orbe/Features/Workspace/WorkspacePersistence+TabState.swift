import Foundation

struct TabState: Codable, Equatable {
  enum Kind: String, Codable, Equatable {
    case terminal
    case harness
  }

  enum Payload: Equatable {
    case terminal(agent: AgentSession?, openedByJob: Bool)
    case harness(conversationId: UUID)
  }

  static let legacyV4UserInfoKey = CodingUserInfoKey(rawValue: "dev.orbe.workspaces.legacyV4")!

  var cwd: String
  var payload: Payload
  var explicitTitle: String?
  var id: Int?

  var kind: Kind {
    switch payload {
    case .terminal: .terminal
    case .harness: .harness
    }
  }

  var agent: AgentSession? {
    if case .terminal(let agent, _) = payload { return agent }
    return nil
  }

  var conversationId: UUID? {
    if case .harness(let id) = payload { return id }
    return nil
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case kind, cwd, agent, openedByJob, conversationId, explicitTitle, id
  }

  init(cwd: String, payload: Payload, explicitTitle: String? = nil, id: Int? = nil) {
    self.cwd = cwd
    self.payload = payload
    self.explicitTitle = explicitTitle
    self.id = id
  }

  init(cwd: String, agent: AgentSession?, openedByJob: Bool = false, explicitTitle: String?) {
    self.init(
      cwd: cwd, payload: .terminal(agent: agent, openedByJob: openedByJob),
      explicitTitle: explicitTitle)
  }

  static func terminal(
    cwd: String, agent: AgentSession? = nil, openedByJob: Bool = false,
    explicitTitle: String? = nil, id: Int? = nil
  ) -> TabState {
    TabState(
      cwd: cwd, payload: .terminal(agent: agent, openedByJob: openedByJob),
      explicitTitle: explicitTitle, id: id)
  }

  static func harness(
    cwd: String, conversationId: UUID, explicitTitle: String? = nil, id: Int? = nil
  ) -> TabState {
    TabState(
      cwd: cwd, payload: .harness(conversationId: conversationId), explicitTitle: explicitTitle,
      id: id)
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    cwd = try c.decode(String.self, forKey: .cwd)
    explicitTitle = try c.decodeIfPresent(String.self, forKey: .explicitTitle)
    id = (try? c.decodeIfPresent(Int.self, forKey: .id)).flatMap {
      TabIdSequence.validIds.contains($0) ? $0 : nil
    }
    let isLegacyV4 = (decoder.userInfo[Self.legacyV4UserInfoKey] as? Bool) == true
    if isLegacyV4 {
      guard !c.contains(.kind) else {
        throw DecodingError.dataCorruptedError(
          forKey: .kind, in: c, debugDescription: "v4 tab must not contain kind")
      }
      guard !c.contains(.conversationId) else {
        throw DecodingError.dataCorruptedError(
          forKey: .conversationId, in: c,
          debugDescription: "v4 tab must not contain conversationId")
      }
      payload = try Self.terminalPayload(from: c)
      return
    }
    let kind = try c.decode(Kind.self, forKey: .kind)
    switch kind {
    case .terminal:
      guard !c.contains(.conversationId) else {
        throw DecodingError.dataCorruptedError(
          forKey: .conversationId, in: c,
          debugDescription: "terminal tab must not contain conversationId")
      }
      payload = try Self.terminalPayload(from: c)
    case .harness:
      guard !c.contains(.agent) else {
        throw DecodingError.dataCorruptedError(
          forKey: .agent, in: c, debugDescription: "harness tab must not contain agent")
      }
      guard !c.contains(.openedByJob) else {
        throw DecodingError.dataCorruptedError(
          forKey: .openedByJob, in: c,
          debugDescription: "harness tab must not contain openedByJob")
      }
      let rawId = try c.decode(String.self, forKey: .conversationId)
      guard let conversationId = UUID(uuidString: rawId) else {
        throw DecodingError.dataCorruptedError(
          forKey: .conversationId, in: c, debugDescription: "invalid conversationId UUID")
      }
      payload = .harness(conversationId: conversationId)
    }
  }

  private static func terminalPayload(
    from c: KeyedDecodingContainer<CodingKeys>
  ) throws -> Payload {
    .terminal(
      agent: try c.decodeIfPresent(AgentSession.self, forKey: .agent),
      openedByJob: try c.decodeIfPresent(Bool.self, forKey: .openedByJob) ?? false)
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(kind, forKey: .kind)
    try c.encode(cwd, forKey: .cwd)
    switch payload {
    case .terminal(let agent, let openedByJob):
      try c.encodeIfPresent(agent, forKey: .agent)
      if openedByJob { try c.encode(true, forKey: .openedByJob) }
    case .harness(let conversationId):
      try c.encode(conversationId.uuidString, forKey: .conversationId)
    }
    try c.encodeIfPresent(explicitTitle, forKey: .explicitTitle)
    try c.encodeIfPresent(id, forKey: .id)
  }
}
