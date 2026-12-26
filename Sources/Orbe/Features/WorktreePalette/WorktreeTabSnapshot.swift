import Foundation

struct WorktreeTabSnapshot: Equatable {
  let cwd: String
  let title: String
  let agentState: String?
  let isActive: Bool

  var agentStateKind: AgentStateIcon.Kind? { AgentStateIcon.tabKind(state: agentState) }

  var occupancy: WorktreeOccupancy { .tab(cwd: cwd, agentState: agentState) }
}

struct WorktreeUsage: Equatable {
  var tabs: [WorktreeTabSnapshot] = []
  var unsavedDocuments: [String] = []
  var jobs: [String] = []

  var occupancies: [WorktreeOccupancy] {
    tabs.map(\.occupancy) + unsavedDocuments.map { .unsavedDocument(path: $0) }
      + jobs.map { .job(path: $0) }
  }
}

enum WorktreeTabAssignment {
  static func assign<Tab>(_ tabs: [Tab], cwd: (Tab) -> String, to worktreePaths: [String])
    -> [String: [Tab]]
  {
    let normalized = worktreePaths.map { ($0, components($0)) }
    var out: [String: [Tab]] = [:]
    for tab in tabs {
      let tabComponents = components(cwd(tab))
      let owner =
        normalized
        .filter { isPrefix($0.1, of: tabComponents) }
        .max { $0.1.count < $1.1.count }
      guard let owner else { continue }
      out[owner.0, default: []].append(tab)
    }
    return out
  }

  static func contained<Item>(_ items: [Item], path: (Item) -> String, in worktreePaths: [String])
    -> [String: [Item]]
  {
    let located = items.map { ($0, components(path($0))) }
    var out: [String: [Item]] = [:]
    for worktreePath in worktreePaths {
      let root = components(worktreePath)
      let inside = located.filter { isPrefix(root, of: $0.1) }.map(\.0)
      if !inside.isEmpty { out[worktreePath] = inside }
    }
    return out
  }

  static func foremost<Item>(_ items: [Item], state: (Item) -> String?) -> Item? {
    items.min { priority(state($0)) < priority(state($1)) }
  }

  private static func priority(_ state: String?) -> Int {
    guard let state, let index = AgentRollup.priorityOrder.firstIndex(of: state) else {
      return AgentRollup.priorityOrder.count
    }
    return index
  }

  private static func components(_ path: String) -> [String] {
    GitWorktreeRoot.normalizedPath(evenIfMissing: path)
      .unicodeScalars.split(separator: "/").map(String.init)
  }

  private static func isPrefix(_ prefix: [String], of path: [String]) -> Bool {
    prefix.count <= path.count && Array(path.prefix(prefix.count)) == prefix
  }
}
