import Foundation

enum AgentRollup {
  static let stateOrder = ["working", "waiting", "done", "idle"]

  static let priorityOrder = ["waiting", "working", "done"]

  static let countedStates = Set(stateOrder)

  static func grandTotal(of workspaces: [Workspace]) -> [String: Int] {
    var counts: [String: Int] = [:]
    for ws in workspaces {
      for (state, count) in ws.agentCounts() { counts[state, default: 0] += count }
    }
    return counts
  }

  static func ordered(_ counts: [String: Int]) -> [(state: String, count: Int)] {
    stateOrder.compactMap { state in
      guard let count = counts[state], count > 0 else { return nil }
      return (state, count)
    }
  }
}

extension Workspace {
  func agentCounts() -> [String: Int] {
    var counts: [String: Int] = [:]
    for tab in tabs where tab.activated {
      guard let state = tab.attentionStatus?.state, AgentRollup.countedStates.contains(state)
      else { continue }
      counts[state, default: 0] += 1
    }
    return counts
  }

  func dormantAgentCount() -> Int {
    tabs.count(where: \.isDormantAgent)
  }
}
