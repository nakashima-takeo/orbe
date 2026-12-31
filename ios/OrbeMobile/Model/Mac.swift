import Foundation

struct Mac: Identifiable, Equatable, Sendable {
  enum Link: Equatable, Sendable {
    case connected(Contents)
    case disconnected(lastConnected: Date)
  }

  struct Contents: Equatable, Sendable {
    var workspaces: [Workspace] = []
    var tabs: [Tab] = []
    var requests: [Request] = []
  }

  struct Workspace: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var path: String
  }

  struct Tab: Identifiable, Equatable, Sendable {
    let id: Int
    let workspaceID: Workspace.ID
    var title: String
    var activity: Activity?
  }

  struct Activity: Equatable, Sendable {
    var agent: String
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

  var contents: Contents? {
    guard case .connected(let contents) = link else { return nil }
    return contents
  }
}

extension Mac.Request {
  enum Owner: Equatable, Sendable {
    case tab(Mac.Tab.ID)
    case job(workspaceID: Mac.Workspace.ID, name: String)
  }
}

struct MacScoped<ID: Hashable & Sendable>: Hashable, Sendable {
  let mac: Mac.ID
  let id: ID
}

typealias WorkspaceRef = MacScoped<Mac.Workspace.ID>
typealias TabRef = MacScoped<Mac.Tab.ID>
typealias RequestRef = MacScoped<Mac.Request.ID>
