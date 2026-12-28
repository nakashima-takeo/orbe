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
    let startsOver = hookReport.state == "idle" || hookReport.agent != session?.command
    let wait = startsOver ? .none : report?.notifiedWait ?? .none
    let nextWait: AgentReport.NotifiedWait = wait == .waiting ? .waiting : .none
    let session =
      session?.updated(command: hookReport.agent, sessionId: hookReport.sessionId)
      ?? AgentSession(command: hookReport.agent, sessionId: hookReport.sessionId)
    if var prior = report, wait.outranks(hookReport) {
      prior.notifiedWait = nextWait
      self = .live(session: session, report: prior)
      return false
    }
    guard let prior = report, prior.state == hookReport.state else {
      self = .live(
        session: session,
        report: AgentReport(
          state: hookReport.state, message: hookReport.message, stateChangedAt: date,
          notifiedWait: nextWait))
      return true
    }
    let keepsMessage = hookReport.message?.source != "tool" && prior.message?.source == "tool"
    self = .live(
      session: session,
      report: AgentReport(
        state: prior.state, message: keepsMessage ? prior.message : hookReport.message,
        stateChangedAt: prior.stateChangedAt, notifiedWait: nextWait))
    return false
  }

  mutating func apply(_ status: ProgramStatus, at date: Date) -> Bool {
    // Claude Code は clear に app を付けない。
    guard case .live(let session, let prior) = self, status.id == nil,
      let app = AgentCatalog.profile(session.command)?.programStatusApp,
      status.app == app || status.state == .clear
    else { return false }
    let next: AgentReport
    if status.state == .blocked {
      let ongoing = prior?.state == "waiting" ? prior : nil
      let keepsMessage = status.kind == .question && ongoing?.message?.source == "tool"
      next = AgentReport(
        state: "waiting",
        message: keepsMessage ? ongoing?.message : status.message.map { AgentMessage(text: $0) },
        stateChangedAt: ongoing?.stateChangedAt ?? date, notifiedWait: .waiting)
    } else {
      guard prior?.notifiedWait == .waiting else { return false }
      next = AgentReport(
        state: status.state == .working ? "working" : "idle", stateChangedAt: date,
        notifiedWait: .justEnded)
    }
    self = .live(session: session, report: next)
    return next.state != prior?.state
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
  enum NotifiedWait: Equatable {
    case none, waiting, justEnded
  }

  var state: String
  var message: AgentMessage?
  var stateChangedAt: Date
  var notifiedWait = NotifiedWait.none
}

extension AgentReport.NotifiedWait {
  fileprivate func outranks(_ hookReport: AgentHookReport) -> Bool {
    let isNotification =
      hookReport.state == "waiting" && hookReport.message?.source == "notification"
    switch self {
    case .none: return false
    case .waiting:
      return isNotification || hookReport.state == "working" || hookReport.state == "done"
    // Notification フックは承認画面より数秒遅れるので、承認とすれ違って届くことがある。
    case .justEnded: return isNotification
    }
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
