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
    if case .live(let session, var report?) = self, session.command == hookReport.agent,
      case .state(var turn) = report.notified
    {
      let sessionId = turn.take(hookReport, isRunning: report.isRunning)
      report.notified = .state(turn)
      self = .live(
        session: session.updated(command: session.command, sessionId: sessionId), report: report)
      return false
    }
    let startsOver = hookReport.state == "idle" || hookReport.agent != session?.command
    let notified: AgentReport.Notified = startsOver ? .nothing : report?.notified ?? .nothing
    let session =
      session?.updated(command: hookReport.agent, sessionId: hookReport.sessionId)
      ?? AgentSession(command: hookReport.agent, sessionId: hookReport.sessionId)
    if let prior = report, notified.outranks(hookReport, at: date) {
      self = .live(session: session, report: prior)
      return false
    }
    let message = hookReport.message.map(AgentReport.Message.text)
    guard let prior = report, prior.state == hookReport.state else {
      self = .live(
        session: session,
        report: AgentReport(
          state: hookReport.state, message: message, stateChangedAt: date, notified: notified))
      return true
    }
    let keepsMessage = hookReport.message?.source != "tool" && prior.message?.isFromTool == true
    self = .live(
      session: session,
      report: AgentReport(
        state: prior.state, message: keepsMessage ? prior.message : message,
        stateChangedAt: prior.stateChangedAt, notified: notified))
    return false
  }

  mutating func apply(_ status: ProgramStatus, at date: Date) -> Bool {
    guard !isDormant, status.id == nil else { return false }
    // clear は送り主を名乗らない。コマンドの終わりと端末の全リセットも clear で届く。
    if status.state == .clear { return applyClear(status, at: date) }
    guard let sender = AgentCatalog.profiles.first(where: { $0.programStatus.app == status.app })
    else { return false }
    switch sender.programStatus.decides {
    case .waits:
      guard session?.command == sender.command else { return false }
      return applyWait(status, at: date)
    case .state:
      if status.state == .working, self == .none { return false }
      return applyState(status, of: sender.command, at: date)
    }
  }

  private mutating func applyClear(_ status: ProgramStatus, at date: Date) -> Bool {
    guard case .live(let session, let prior?) = self else { return false }
    if case .state = prior.notified {
      self = .live(session: session, report: nil)
      return true
    }
    return applyWait(status, at: date)
  }

  private mutating func applyWait(_ status: ProgramStatus, at date: Date) -> Bool {
    guard case .live(let session, let prior?) = self else { return false }
    let next: AgentReport
    if status.state == .blocked {
      let ongoing = prior.state == "waiting" ? prior : nil
      let keepsMessage = status.kind == .question && ongoing?.message?.isFromTool == true
      next = AgentReport(
        state: "waiting", message: keepsMessage ? ongoing?.message : status.reportMessage,
        stateChangedAt: ongoing?.stateChangedAt ?? date, notified: .wait)
    } else {
      guard prior.notified == .wait else { return false }
      next = AgentReport(
        state: status.state == .working ? "working" : "idle", stateChangedAt: date,
        notified: .waitEnded(at: date))
    }
    self = .live(session: session, report: next)
    return next.state != prior.state
  }

  private mutating func applyState(
    _ status: ProgramStatus, of command: String, at date: Date
  ) -> Bool {
    let current = session?.command == command ? self : .none
    var session = current.session ?? AgentSession(command: command, sessionId: nil)
    let prior = current.report
    var turn = AgentReport.Turn(continuing: prior, of: command)
    let state: String
    var message: AgentReport.Message?
    switch status.state {
    case .working:
      state = "working"
      if prior?.isRunning != true { turn = AgentReport.Turn() }
    case .blocked:
      state = "waiting"
      let question = status.kind == .question ? turn.question : nil
      message = question.map(AgentReport.Message.text) ?? status.reportMessage
    case .done:
      state = "done"
      session = session.updated(command: command, sessionId: turn.completion?.sessionId)
      message = turn.completion?.message.map(AgentReport.Message.text)
    case .error:
      state = "done"
      message = .turnFailed(detail: status.message)
    case .idle, .clear:
      state = "idle"
    }
    let ongoing = prior?.state == state ? prior : nil
    self = .live(
      session: session,
      report: AgentReport(
        state: state, message: message, stateChangedAt: ongoing?.stateChangedAt ?? date,
        notified: .state(turn)))
    return ongoing == nil
  }
}

extension ProgramStatus {
  fileprivate var reportMessage: AgentReport.Message? {
    message.map { .text(AgentMessage(text: $0)) }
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
  enum Message: Equatable {
    case text(AgentMessage)
    case turnFailed(detail: String?)
  }

  enum Notified: Equatable {
    case nothing, wait
    case waitEnded(at: Date)
    case state(Turn)
  }

  struct Turn: Equatable {
    var hasConversation = false
    var completion: AgentHookReport?
    var question: AgentMessage?
  }

  var state: String
  var message: Message?
  var stateChangedAt: Date
  var notified = Notified.nothing
}

extension AgentReport {
  fileprivate var isRunning: Bool { state == "working" || state == "waiting" }

  mutating func reset() {
    state = "idle"
    if case .state = notified { return }
    notified = .nothing
  }
}

extension AgentReport.Message {
  fileprivate var isFromTool: Bool {
    if case .text(let message) = self { return message.source == "tool" }
    return false
  }
}

extension AgentReport.Turn {
  fileprivate init(continuing report: AgentReport?, of command: String) {
    if case .state(let turn)? = report?.notified {
      self = turn
      return
    }
    guard let report, case .text(let message)? = report.message else { return }
    switch report.state {
    case "waiting": question = message
    case "done": completion = AgentHookReport(agent: command, state: "done", message: message)
    default: break
    }
  }

  fileprivate mutating func take(_ report: AgentHookReport, isRunning: Bool) -> String? {
    question = report.state == "waiting" ? report.message : nil
    if report.state == "done" {
      completion = report
      return nil
    }
    guard isRunning, !hasConversation, let sessionId = AgentSession.sanitized(report.sessionId)
    else { return nil }
    hasConversation = true
    return sessionId
  }
}

extension AgentReport.Notified {
  // 待ちが終わってから、承認とすれ違った Notification フックは遅くて 1.43 秒、次の待ちの Notification フックは早くて 6.14 秒で届く（実測）。
  private static let crossingWindow: TimeInterval = 5

  fileprivate func outranks(_ hookReport: AgentHookReport, at date: Date) -> Bool {
    let isNotification =
      hookReport.state == "waiting" && hookReport.message?.source == "notification"
    switch self {
    case .nothing, .state: return false
    case .wait:
      return isNotification || hookReport.state == "working" || hookReport.state == "done"
    case .waitEnded(let end):
      return isNotification && date.timeIntervalSince(end) <= Self.crossingWindow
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
