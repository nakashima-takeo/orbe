import Foundation

struct TabState: Codable, Equatable {
  enum Kind: String, Codable, Equatable {
    case terminal
    case harness
  }

  enum Payload: Equatable {
    case terminal(agent: AgentSession?)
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
    if case .terminal(let agent) = payload { return agent }
    return nil
  }

  var conversationId: UUID? {
    if case .harness(let id) = payload { return id }
    return nil
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case kind, cwd, agent, conversationId, explicitTitle, id
  }

  init(cwd: String, payload: Payload, explicitTitle: String? = nil, id: Int? = nil) {
    self.cwd = cwd
    self.payload = payload
    self.explicitTitle = explicitTitle
    self.id = id
  }

  init(cwd: String, agent: AgentSession?, explicitTitle: String?) {
    self.init(cwd: cwd, payload: .terminal(agent: agent), explicitTitle: explicitTitle)
  }

  static func terminal(
    cwd: String, agent: AgentSession? = nil, explicitTitle: String? = nil, id: Int? = nil
  ) -> TabState {
    TabState(cwd: cwd, payload: .terminal(agent: agent), explicitTitle: explicitTitle, id: id)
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
      payload = .terminal(agent: try c.decodeIfPresent(AgentSession.self, forKey: .agent))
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
      payload = .terminal(agent: try c.decodeIfPresent(AgentSession.self, forKey: .agent))
    case .harness:
      guard !c.contains(.agent) else {
        throw DecodingError.dataCorruptedError(
          forKey: .agent, in: c, debugDescription: "harness tab must not contain agent")
      }
      let rawId = try c.decode(String.self, forKey: .conversationId)
      guard let conversationId = UUID(uuidString: rawId) else {
        throw DecodingError.dataCorruptedError(
          forKey: .conversationId, in: c, debugDescription: "invalid conversationId UUID")
      }
      payload = .harness(conversationId: conversationId)
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(kind, forKey: .kind)
    try c.encode(cwd, forKey: .cwd)
    switch payload {
    case .terminal(let agent):
      try c.encodeIfPresent(agent, forKey: .agent)
    case .harness(let conversationId):
      try c.encode(conversationId.uuidString, forKey: .conversationId)
    }
    try c.encodeIfPresent(explicitTitle, forKey: .explicitTitle)
    try c.encodeIfPresent(id, forKey: .id)
  }
}
