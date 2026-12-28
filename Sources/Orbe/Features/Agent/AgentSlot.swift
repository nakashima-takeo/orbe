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

  mutating func apply(_ hookReport: AgentHookReport, at date: Date) -> Bool {
    if isDormant { return false }
    if hookReport.state == "clear" {
      let hadAgent = self != .none
      self = .none
      return hadAgent
    }
    let session =
      session?.updated(command: hookReport.agent, sessionId: hookReport.sessionId)
      ?? AgentSession(command: hookReport.agent, sessionId: hookReport.sessionId)
    guard let prior = report, prior.state == hookReport.state else {
      self = .live(
        session: session,
        report: AgentReport(
          state: hookReport.state, message: hookReport.message, stateChangedAt: date))
      return true
    }
    let keepsMessage = hookReport.message?.source != "tool" && prior.message?.source == "tool"
    self = .live(
      session: session,
      report: AgentReport(
        state: prior.state, message: keepsMessage ? prior.message : hookReport.message,
        stateChangedAt: prior.stateChangedAt))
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
    let safeId = Self.sanitized(sessionId)
    return AgentSession(
      command: command,
      sessionId: safeId ?? (command == self.command ? self.sessionId : nil))
  }
}
