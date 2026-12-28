import Foundation
import OrbeSessionLog
import OrbeTerminalWire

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

  var identity: SessionEvent.Agent? {
    guard let session, let sessionId = session.sessionId else { return nil }
    return SessionEvent.Agent(command: session.command, sessionId: sessionId)
  }

  // 状態が変わったかを返す。
  mutating func apply(_ hookReport: AgentHookReport, at date: Date) -> Bool {
    if isDormant { return false }
    if hookReport.state == AgentHookReport.clearedState {
      let hadAgent = self != .none
      self = .none
      return hadAgent
    }
    let session =
      session?.updated(command: hookReport.agent, sessionId: hookReport.sessionId)
      ?? AgentSession(command: hookReport.agent, sessionId: hookReport.sessionId)
    let message = hookReport.message.map {
      AgentMessage(text: $0, source: hookReport.messageSource)
    }
    guard let prior = report, prior.state == hookReport.state else {
      self = .live(
        session: session,
        report: AgentReport(state: hookReport.state, message: message, stateChangedAt: date))
      return true
    }
    let keepsMessage = message?.source != "tool" && prior.message?.source == "tool"
    self = .live(
      session: session,
      report: AgentReport(
        state: prior.state, message: keepsMessage ? prior.message : message,
        stateChangedAt: prior.stateChangedAt))
    return false
  }
}

struct AgentReport: Encodable, Equatable {
  var state: String
  var message: AgentMessage?
  var stateChangedAt: Date
}

extension AgentReport: Decodable {
  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    state = try values.decode(String.self, forKey: .state)
    message = try? values.decode(AgentMessage.self, forKey: .message)
    stateChangedAt = try values.decode(Date.self, forKey: .stateChangedAt)
  }
}

extension AgentSession {
  func updated(command: String, sessionId: String?) -> AgentSession {
    let safeId = Self.sanitized(sessionId)
    return AgentSession(
      command: command,
      sessionId: safeId ?? (command == self.command ? self.sessionId : nil))
  }
}
