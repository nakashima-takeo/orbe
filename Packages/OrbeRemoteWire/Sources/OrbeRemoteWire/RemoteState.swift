import Foundation

public struct RemoteState: Codable, Equatable, Sendable {
  public let workspaces: [Workspace]
  public let tabs: [Tab]
  public let requests: [RemoteRequest]
  public let starts: [Start]

  private enum CodingKeys: CodingKey {
    case workspaces, tabs, requests, starts
  }

  public init(
    workspaces: [Workspace], tabs: [Tab], requests: [RemoteRequest], starts: [Start] = []
  ) {
    self.workspaces = workspaces
    self.tabs = tabs
    self.requests = requests
    self.starts = starts
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    workspaces = try container.decode([Workspace].self, forKey: .workspaces)
    tabs = try container.decode([Tab].self, forKey: .tabs)
    requests = try container.decodeIfPresent([RemoteRequest].self, forKey: .requests) ?? []
    starts = try container.decodeIfPresent([Start].self, forKey: .starts) ?? []
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(workspaces, forKey: .workspaces)
    try container.encode(tabs, forKey: .tabs)
    try container.encode(requests, forKey: .requests)
    if !starts.isEmpty { try container.encode(starts, forKey: .starts) }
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
    public var startId: UUID?

    public var id: Int { tabId }

    public init(
      tabId: Int, workspaceId: UUID, order: Int, title: String, kind: String, agent: String?,
      agentState: String?, stateChangedAt: RemoteTimestamp?, message: String?, dormant: Bool,
      heldByJob: Bool, acceptsInstruction: Bool?,
      queuedInstructions: [QueuedInstruction]? = nil, startId: UUID? = nil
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
      self.startId = startId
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

  public struct Start: Codable, Equatable, Identifiable, Sendable {
    public let startId: UUID
    public let workspaceId: UUID
    public let agent: String
    public let state: String
    public let startedAt: RemoteTimestamp
    public let promptExcerpt: String?
    public let number: Int?
    public let title: String?
    public let message: String?
    public let stateChangedAt: RemoteTimestamp?

    public var id: UUID { startId }

    public init(
      startId: UUID, workspaceId: UUID, agent: String, state: String, startedAt: RemoteTimestamp,
      promptExcerpt: String? = nil, number: Int? = nil, title: String? = nil,
      message: String? = nil, stateChangedAt: RemoteTimestamp? = nil
    ) {
      self.startId = startId
      self.workspaceId = workspaceId
      self.agent = agent
      self.state = state
      self.startedAt = startedAt
      self.promptExcerpt = promptExcerpt
      self.number = number
      self.title = title
      self.message = message
      self.stateChangedAt = stateChangedAt
    }
  }
}

public struct RemoteStateChange: Codable, Equatable, Sendable {
  public let workspaces: Rows<RemoteState.Workspace>
  public let tabs: Rows<RemoteState.Tab>
  public let requests: Rows<RemoteRequest>
  public let starts: Rows<RemoteState.Start>

  private enum CodingKeys: CodingKey {
    case workspaces, tabs, requests, starts
  }

  public init(
    workspaces: Rows<RemoteState.Workspace>, tabs: Rows<RemoteState.Tab>,
    requests: Rows<RemoteRequest>, starts: Rows<RemoteState.Start> = Rows()
  ) {
    self.workspaces = workspaces
    self.tabs = tabs
    self.requests = requests
    self.starts = starts
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    workspaces = try container.decode(Rows<RemoteState.Workspace>.self, forKey: .workspaces)
    tabs = try container.decode(Rows<RemoteState.Tab>.self, forKey: .tabs)
    requests =
      try container.decodeIfPresent(Rows<RemoteRequest>.self, forKey: .requests) ?? Rows()
    starts =
      try container.decodeIfPresent(Rows<RemoteState.Start>.self, forKey: .starts) ?? Rows()
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(workspaces, forKey: .workspaces)
    try container.encode(tabs, forKey: .tabs)
    try container.encode(requests, forKey: .requests)
    if starts != Rows() { try container.encode(starts, forKey: .starts) }
  }

  public struct Rows<Row>: Codable, Equatable, Sendable
  where Row: Codable & Equatable & Identifiable & Sendable, Row.ID: Codable & Sendable {
    public let changed: [Row]
    public let removed: [Row.ID]

    public init(changed: [Row] = [], removed: [Row.ID] = []) {
      self.changed = changed
      self.removed = removed
    }
  }
}
