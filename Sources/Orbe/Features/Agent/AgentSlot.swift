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

  struct Applied {
    var hasChangedState: Bool
    var date: Date
    var reason: String?
  }

  // 反映しない報告では nil を返す。
  mutating func apply(_ report: TerminalReport, receivedAt: Date) -> Applied? {
    switch report {
    case .hook(let bytes):
      guard let report = AgentHookReport(bytes)?.validated else { return nil }
      let date = AgentReport.time(report.reportedAt, receivedAt: receivedAt)
      return Applied(
        hasChangedState: apply(report, at: date), date: date, reason: report.reason)
    case .programStatus(let status, let reportedAt):
      let date = AgentReport.time(reportedAt, receivedAt: receivedAt)
      return Applied(hasChangedState: apply(status.validated, at: date), date: date)
    }
  }

  // 状態が変わったかを返す。
  private mutating func apply(_ hookReport: AgentHookReport, at date: Date) -> Bool {
    if isDormant { return false }
    if hookReport.state == AgentHookReport.clearedState {
      let hadAgent = self != .none
      self = .none
      return hadAgent
    }
    let startsOver = hookReport.state == "idle" || hookReport.agent != session?.command
    let wait: AgentReport.NotifiedWait = startsOver ? .none : report?.notifiedWait ?? .none
    let session =
      session?.updated(command: hookReport.agent, sessionId: hookReport.sessionId)
      ?? AgentSession(command: hookReport.agent, sessionId: hookReport.sessionId)
    if let prior = report, wait.outranks(hookReport, at: date) {
      self = .live(session: session, report: prior)
      return false
    }
    let message = hookReport.message.map {
      AgentMessage(text: $0, source: hookReport.messageSource)
    }
    guard let prior = report, prior.state == hookReport.state else {
      self = .live(
        session: session,
        report: AgentReport(
          state: hookReport.state, message: message, stateChangedAt: date, notifiedWait: wait))
      return true
    }
    let keepsMessage = message?.source != "tool" && prior.message?.source == "tool"
    self = .live(
      session: session,
      report: AgentReport(
        state: prior.state, message: keepsMessage ? prior.message : message,
        stateChangedAt: prior.stateChangedAt, notifiedWait: wait))
    return false
  }

  private mutating func apply(_ status: ProgramStatus, at date: Date) -> Bool {
    // Claude Code は clear に app を付けない。
    guard case .live(let session, let prior?) = self,
      let app = AgentCatalog.profile(session.command)?.programStatusApp,
      status.app == app || status.state == .clear
    else { return false }
    let next: AgentReport
    if status.state == .blocked {
      let ongoing = prior.state == "waiting" ? prior : nil
      let keepsMessage = status.kind == .question && ongoing?.message?.source == "tool"
      next = AgentReport(
        state: "waiting",
        message: keepsMessage ? ongoing?.message : status.message.map { AgentMessage(text: $0) },
        stateChangedAt: ongoing?.stateChangedAt ?? date, notifiedWait: .waiting)
    } else {
      guard prior.notifiedWait == .waiting else { return false }
      next = AgentReport(
        state: status.state == .working ? "working" : "idle", stateChangedAt: date,
        notifiedWait: .ended(at: date))
    }
    self = .live(session: session, report: next)
    return next.state != prior.state
  }
}

struct AgentReport: Equatable {
  enum NotifiedWait: Equatable {
    case none, waiting
    case ended(at: Date)
  }

  var state: String
  var message: AgentMessage?
  var stateChangedAt: Date
  var notifiedWait = NotifiedWait.none
}

extension AgentReport.NotifiedWait {
  // 待ちが終わってから、承認とすれ違った Notification フックは遅くて 1.43 秒、次の待ちの Notification フックは早くて 6.14 秒で届く（実測）。
  private static let crossingWindow: TimeInterval = 5

  fileprivate func outranks(_ hookReport: AgentHookReport, at date: Date) -> Bool {
    let isNotification = hookReport.messageSource == "notification"
    switch (self, hookReport.state) {
    case (.waiting, "working"), (.waiting, "done"): return true
    case (.waiting, "waiting"): return isNotification || hookReport.message == nil
    // CLI は、hook の報告が受け取られるのを待たずに、待ちの始まりと終わりを通知することがある。
    case (.ended(let end), "waiting"):
      return date <= end || isNotification && date.timeIntervalSince(end) <= Self.crossingWindow
    default: return false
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
