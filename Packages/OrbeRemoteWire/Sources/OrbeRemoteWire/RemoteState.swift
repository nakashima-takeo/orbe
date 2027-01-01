import Foundation

public struct RemoteState: Codable, Equatable, Sendable {
  public let workspaces: [Workspace]
  public let tabs: [Tab]
  public let requests: [RemoteRequest]

  public init(workspaces: [Workspace], tabs: [Tab], requests: [RemoteRequest]) {
    self.workspaces = workspaces
    self.tabs = tabs
    self.requests = requests
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    workspaces = try container.decode([Workspace].self, forKey: .workspaces)
    tabs = try container.decode([Tab].self, forKey: .tabs)
    requests = try container.decodeIfPresent([RemoteRequest].self, forKey: .requests) ?? []
  }

  public struct Workspace: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let rootPath: String
    public let order: Int

    public init(id: UUID, name: String, rootPath: String, order: Int) {
      self.id = id
      self.name = name
      self.rootPath = rootPath
      self.order = order
    }
  }

  public struct Tab: Codable, Equatable, Identifiable, Sendable {
    public let tabId: Int
    public let workspaceId: UUID
    public let order: Int
    public let title: String
    public let kind: String
    public let agent: String?
    public let agentState: String?
    public let stateChangedAt: RemoteTimestamp?
    public let message: String?
    public let dormant: Bool
    public let heldByJob: Bool
    public let acceptsInstruction: Bool?
    public let queuedInstructions: [QueuedInstruction]?

    public var id: Int { tabId }

    public init(
      tabId: Int, workspaceId: UUID, order: Int, title: String, kind: String, agent: String?,
      agentState: String?, stateChangedAt: RemoteTimestamp?, message: String?, dormant: Bool,
      heldByJob: Bool, acceptsInstruction: Bool?,
      queuedInstructions: [QueuedInstruction]? = nil
    ) {
      self.tabId = tabId
      self.workspaceId = workspaceId
      self.order = order
      self.title = title
      self.kind = kind
      self.agent = agent
      self.agentState = agentState
      self.stateChangedAt = stateChangedAt
      self.message = message
      self.dormant = dormant
      self.heldByJob = heldByJob
      self.acceptsInstruction = acceptsInstruction
      self.queuedInstructions = queuedInstructions
    }
  }

  public struct QueuedInstruction: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let text: String

    public init(id: UUID, text: String) {
      self.id = id
      self.text = text
    }
  }
}

public struct RemoteStateChange: Codable, Equatable, Sendable {
  public let workspaces: Rows<RemoteState.Workspace>
  public let tabs: Rows<RemoteState.Tab>
  public let requests: Rows<RemoteRequest>

  public init(
    workspaces: Rows<RemoteState.Workspace>, tabs: Rows<RemoteState.Tab>,
    requests: Rows<RemoteRequest>
  ) {
    self.workspaces = workspaces
    self.tabs = tabs
    self.requests = requests
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    workspaces = try container.decode(Rows<RemoteState.Workspace>.self, forKey: .workspaces)
    tabs = try container.decode(Rows<RemoteState.Tab>.self, forKey: .tabs)
    requests =
      try container.decodeIfPresent(Rows<RemoteRequest>.self, forKey: .requests)
      ?? Rows(changed: [], removed: [])
  }

  public struct Rows<Row>: Codable, Equatable, Sendable
  where Row: Codable & Equatable & Identifiable & Sendable, Row.ID: Codable & Sendable {
    public let changed: [Row]
    public let removed: [Row.ID]

    public init(changed: [Row], removed: [Row.ID]) {
      self.changed = changed
      self.removed = removed
    }
  }
}
