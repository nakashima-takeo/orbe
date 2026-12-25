import Foundation

enum AgentSlot: Equatable {
  case none
  case dormant(AgentSession)
  case live(session: AgentSession, report: AgentReport?)
}

extension AgentSlot {
  var session: AgentSession? {
    switch self {
    case .none: return nil
    case .dormant(let s), .live(let s, _): return s
    }
  }

  var report: AgentReport? {
    if case .live(_, let r) = self { return r }
    return nil
  }

  var isDormant: Bool {
    if case .dormant = self { return true }
    return false
  }
}

struct AgentHookReport: Equatable {
  var agent: String
  var state: String
  var sessionId: String?
  var message: AgentMessage?
  var reason: String?

  init(
    agent: String, state: String, sessionId: String? = nil, message: AgentMessage? = nil,
    reason: String? = nil
  ) {
    self.agent = agent
    self.state = state
    self.sessionId = sessionId
    self.message = message
    self.reason = reason
  }
}

struct AgentReport: Equatable {
  var state: String
  var message: AgentMessage?
  var stateChangedAt: Date
}

extension AgentSession {
  func updated(command: String, sessionId: String?) -> AgentSession {
    let safeId = sessionId.flatMap { AgentCatalog.isSafeSessionId($0) ? $0 : nil }
    return AgentSession(
      command: command,
      sessionId: safeId ?? (command == self.command ? self.sessionId : nil))
  }
}
