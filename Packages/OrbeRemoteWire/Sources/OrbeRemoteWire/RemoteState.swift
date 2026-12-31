import Foundation

public struct RemoteState: Codable, Equatable, Sendable {
  public let workspaces: [Workspace]
  public let tabs: [Tab]

  public init(workspaces: [Workspace], tabs: [Tab]) {
    self.workspaces = workspaces
    self.tabs = tabs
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

    public var id: Int { tabId }

    public init(
      tabId: Int, workspaceId: UUID, order: Int, title: String, kind: String, agent: String?,
      agentState: String?, stateChangedAt: RemoteTimestamp?, message: String?, dormant: Bool,
      heldByJob: Bool, acceptsInstruction: Bool?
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
    }
  }
}

public struct RemoteStateChange: Codable, Equatable, Sendable {
  public let workspaces: Rows<RemoteState.Workspace>
  public let tabs: Rows<RemoteState.Tab>

  public init(workspaces: Rows<RemoteState.Workspace>, tabs: Rows<RemoteState.Tab>) {
    self.workspaces = workspaces
    self.tabs = tabs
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
