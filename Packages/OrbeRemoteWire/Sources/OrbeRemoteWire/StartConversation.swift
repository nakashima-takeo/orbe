import Foundation

public struct StartOptionsRequest: Codable, Equatable, Sendable {
  public var workspaceId: UUID

  public init(workspaceId: UUID) {
    self.workspaceId = workspaceId
  }
}

public struct StartOptions: Codable, Equatable, Sendable {
  public var agents: [Agent]

  public init(agents: [Agent]) {
    self.agents = agents
  }

  public struct Agent: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var isDefault: Bool

    public init(id: String, isDefault: Bool) {
      self.id = id
      self.isDefault = isDefault
    }
  }
}

public struct StartConversationRequest: Codable, Equatable, Sendable {
  public var workspaceId: UUID
  public var agent: String
  public var prompt: String
  public var requestId: UUID
  public var source: String?

  public init(
    workspaceId: UUID, agent: String, prompt: String, requestId: UUID, source: String? = nil
  ) {
    self.workspaceId = workspaceId
    self.agent = agent
    self.prompt = prompt
    self.requestId = requestId
    self.source = source
  }
}

public struct StartConversationReply: Codable, Equatable, Sendable {
  public enum Outcome: String, Codable, Sendable {
    case started
    case notStarted = "not_started"
    case failed
    case unknown
  }

  public var outcome: Outcome
  public var tabId: Int?
  public var message: String?
  public var stateChangedAt: RemoteTimestamp?

  public init(
    outcome: Outcome, tabId: Int? = nil, message: String? = nil,
    stateChangedAt: RemoteTimestamp? = nil
  ) {
    self.outcome = outcome
    self.tabId = tabId
    self.message = message
    self.stateChangedAt = stateChangedAt
  }
}

public struct StartRequest: Codable, Equatable, Sendable {
  public var startId: UUID

  public init(startId: UUID) {
    self.startId = startId
  }
}

public struct StartContent: Codable, Equatable, Sendable {
  public var prompt: String
  public var source: String?

  public init(prompt: String, source: String? = nil) {
    self.prompt = prompt
    self.source = source
  }
}

public struct CancelStartRequest: Codable, Equatable, Sendable {
  public var startId: UUID
  public var requestId: UUID

  public init(startId: UUID, requestId: UUID) {
    self.startId = startId
    self.requestId = requestId
  }
}

public struct CancelStartReply: Codable, Equatable, Sendable {
  public enum Outcome: String, Codable, Sendable {
    case cancelled
    case notFound = "not_found"
    case unknown
  }

  public var outcome: Outcome

  public init(outcome: Outcome) { self.outcome = outcome }
}

public struct DismissStartReply: Codable, Equatable, Sendable {
  public enum Outcome: String, Codable, Sendable {
    case dismissed
  }

  public var outcome: Outcome

  public init(outcome: Outcome) { self.outcome = outcome }
}
