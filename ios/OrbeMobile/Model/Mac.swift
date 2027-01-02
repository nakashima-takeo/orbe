import Foundation

struct Mac: Identifiable, Equatable, Sendable {
  enum Link: Equatable, Sendable {
    case connecting
    case connected
    case unreachable(Obstacle, lastConnected: Date?)
  }

  enum Obstacle: Equatable, Sendable {
    case networkOff
    case relayUnreachable, relayLimit, relayRefused, macAbsent
    case tailscaleOff, noAnswer
    case unresponsive, notRegistered, outdatedOrbe
  }

  struct Contents: Equatable, Sendable {
    var workspaces: [Workspace] = []
    var tabs: [Tab] = []
    var requests: [Request] = []
    var starts: [Start] = []
  }

  struct Workspace: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var path: String
  }

  enum TabKind: Equatable, Sendable {
    case terminal, harness
  }

  struct Tab: Identifiable, Equatable, Sendable {
    let id: Int
    let workspaceID: Workspace.ID
    var title: String
    var kind = TabKind.terminal
    var agent: String?
    var activity: Activity?
    var isDormant = false
    var isHeldByJob = false
    var acceptsInstruction = false
    var startID: Start.ID?
    var queued: [QueuedInstruction] = []
  }

  struct QueuedInstruction: Identifiable, Hashable, Sendable {
    let id: UUID
    let text: String
  }

  struct Start: Identifiable, Equatable, Sendable {
    let id: UUID
    let workspaceID: Workspace.ID
    let agent: String
    var state: State
    var number: Int?
    var name: String?
    var excerpt: String?
    var message: String?
    var stateChangedAt: Date?
  }

  struct Activity: Equatable, Sendable {
    var state: AgentState
    var changedAt: Date
  }

  enum AgentState: Equatable, Sendable {
    case waiting
    case done(message: String?)
    case working
    case idle
  }

  struct Request: Identifiable, Equatable, Sendable {
    let id: String
    let owner: Owner
    var agent: String
    var heading: String
    var raisedAt: Date
    var isAnswerable: Bool
  }

  let id: UUID
  var name: String
  var link: Link
  var contents: Contents?
  var clockOffset: TimeInterval = 0
  var snapshotID: UUID?
  var endedRequests: Set<Request.ID> = []
  var offersWorktrees = false
  var offersQueue = false
}

extension Mac.Request {
  enum Owner: Equatable, Sendable {
    case tab(Mac.Tab.ID)
    case background(tab: Mac.Tab.ID, folder: String)
    case job(workspaceID: Mac.Workspace.ID, name: String)
  }
}

extension Mac.Start {
  enum State: Equatable, Sendable {
    case starting, notStarted, failed, unknown
  }

  struct Content: Equatable, Sendable {
    let prompt: String
    let source: WorktreeSource.ID?
  }
}

struct MacScoped<ID: Hashable & Sendable>: Hashable, Sendable {
  let mac: Mac.ID
  let id: ID
}

struct QueuedRef: Hashable, Sendable {
  let tab: TabRef
  let id: Mac.QueuedInstruction.ID
}

typealias WorkspaceRef = MacScoped<Mac.Workspace.ID>
typealias TabRef = MacScoped<Mac.Tab.ID>
typealias RequestRef = MacScoped<Mac.Request.ID>
typealias StartRef = MacScoped<Mac.Start.ID>
