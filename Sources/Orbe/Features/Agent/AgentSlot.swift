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
    var exchange: ExchangeReport?
  }

  // 反映しない報告では nil を返す。
  mutating func apply(_ report: TerminalReport, receivedAt: Date) -> Applied? {
    switch report {
    case .hook(let bytes):
      guard let report = AgentHookReport(bytes)?.validated else { return nil }
      let date = AgentReport.time(report.reportedAt, receivedAt: receivedAt)
      return Applied(
        hasChangedState: apply(report, at: date), date: date, reason: report.reason,
        exchange: ExchangeReport(report))
    case .programStatus(let status, let reportedAt):
      let date = AgentReport.time(reportedAt, receivedAt: receivedAt)
      let hasChangedState = apply(status.validated, at: date)
      return Applied(
        hasChangedState: hasChangedState, date: date,
        exchange: ExchangeReport(status, appliedTo: self))
    case .commandEnd(let reportedAt):
      let date = AgentReport.time(reportedAt, receivedAt: receivedAt)
      return Applied(hasChangedState: endCommand(at: date), date: date)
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
    if case .live(let session, let report?) = self, session.command == hookReport.agent,
      case .state(let turn) = report.notified
    {
      self = turn.taking(hookReport, at: date, session: session, report: report)
      return false
    }
    let priorEnding = hookReport.agent == session?.command ? report?.ending : nil
    // 待ちの間は done を反映できない。読み替えると応答文が失われるので、working の報告のまま預かる。
    let hookReport =
      report?.notified == .wait ? hookReport : hookReport.settled(by: priorEnding, at: date)
    let ending = AgentReport.Ending(after: priorEnding, hookReport, at: date)
    let startsOver = hookReport.state == "idle" || hookReport.agent != session?.command
    let notified: AgentReport.Notified = startsOver ? .nothing : report?.notified ?? .nothing
    let session =
      session?.updated(command: hookReport.agent, sessionId: hookReport.sessionId)
      ?? AgentSession(command: hookReport.agent, sessionId: hookReport.sessionId)
    if var prior = report, notified.outranks(hookReport, at: date) {
      prior.ending = ending
      self = .live(session: session, report: prior)
      return false
    }
    let message = hookReport.agentMessage.map(AgentReport.Message.text)
    guard let prior = report, prior.state == hookReport.state else {
      self = .live(
        session: session,
        report: AgentReport(
          state: hookReport.state, message: message, stateChangedAt: date, notified: notified,
          ending: ending))
      return true
    }
    let keepsMessage = hookReport.messageSource != "tool" && prior.message?.isFromTool == true
    self = .live(
      session: session,
      report: AgentReport(
        state: prior.state, message: keepsMessage ? prior.message : message,
        stateChangedAt: prior.stateChangedAt, notified: notified, ending: ending))
    return false
  }

  private mutating func endCommand(at date: Date) -> Bool {
    if case .live(let session, let prior?) = self, case .state = prior.notified {
      self = .live(session: session, report: nil)
      return true
    }
    return endWait(as: "idle", at: date)
  }

  private mutating func apply(_ status: ProgramStatus, at date: Date) -> Bool {
    if isDormant { return false }
    // clear は送り主を名乗らない。
    if status.state == .clear { return endWait(as: "idle", at: date) }
    guard let sender = AgentCatalog.profiles.first(where: { $0.programStatus.app == status.app })
    else { return false }
    switch sender.programStatus.decides {
    case .hookGaps:
      guard session?.command == sender.command else { return false }
      switch status.state {
      case .blocked: return startWait(status, at: date)
      case .done: return finish(at: date)
      case .working: return endWait(as: "working", at: date)
      case .idle, .error, .clear: return endWait(as: "idle", at: date)
      }
    case .state:
      if status.state == .working, self == .none { return false }
      return applyState(status, of: sender.command, at: date)
    }
  }

  private mutating func startWait(_ status: ProgramStatus, at date: Date) -> Bool {
    guard case .live(let session, let prior?) = self else { return false }
    let ongoing = prior.state == "waiting" ? prior : nil
    let keepsMessage = status.kind == .question && ongoing?.message?.isFromTool == true
    self = .live(
      session: session,
      report: AgentReport(
        state: "waiting", message: keepsMessage ? ongoing?.message : status.reportMessage,
        stateChangedAt: ongoing?.stateChangedAt ?? date, notified: .wait, ending: prior.ending))
    return ongoing == nil
  }

  private mutating func finish(at date: Date) -> Bool {
    guard case .live(let session, let prior?) = self, prior.isRunning else { return false }
    _ = endWait(as: "idle", at: date)
    var report = report ?? prior
    if case .reported(let message)? = prior.ending {
      report = AgentReport(
        state: "done", message: message.map(AgentReport.Message.text), stateChangedAt: date,
        notified: report.notified)
    } else {
      report.ending = .notified(at: date)
    }
    self = .live(session: session, report: report)
    return report.state != prior.state
  }

  private mutating func endWait(as state: String, at date: Date) -> Bool {
    guard case .live(let session, let prior?) = self, prior.notified == .wait else { return false }
    self = .live(
      session: session,
      report: AgentReport(
        state: state, stateChangedAt: date, notified: .waitEnded(at: date),
        ending: state == "working" ? prior.ending : nil))
    return state != prior.state
  }

  private mutating func applyState(
    _ status: ProgramStatus, of command: String, at date: Date
  ) -> Bool {
    let current = session?.command == command ? self : .none
    var session = current.session ?? AgentSession(command: command, sessionId: nil)
    let prior = current.report
    var turn = AgentReport.Turn(continuing: prior)
    // CLI は、同じ完了を送り直すことがある。
    if status.endsTurn, turn.endedAt != nil, prior?.state == "idle" { return false }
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
    case .idle:
      state = "idle"
    case .clear:
      return false
    }
    turn.endedAt = status.endsTurn ? turn.endedAt ?? date : nil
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
  fileprivate var endsTurn: Bool { state == .done || state == .error }

  fileprivate var reportMessage: AgentReport.Message? {
    message.map { .text(AgentMessage(text: $0)) }
  }
}

extension AgentHookReport {
  fileprivate var agentMessage: AgentMessage? {
    message.map { AgentMessage(text: $0, source: messageSource, questions: questions ?? []) }
  }

  fileprivate func settled(by ending: AgentReport.Ending?, at date: Date) -> AgentHookReport {
    guard let completion, case .notified(let end)? = ending, date <= end else { return self }
    var report = self
    (report.state, report.completion) = ("done", nil)
    (report.message, report.messageSource) = (completion.message, "tool")
    return report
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

  struct Completion: Equatable {
    var sessionId: String?
    var message: AgentMessage?
  }

  struct Turn: Equatable {
    var hasConversation = false
    var completion: Completion?
    var question: AgentMessage?
    var endedAt: Date?
  }

  enum Ending: Equatable {
    case reported(AgentMessage?)
    // 端末ホストが詰まると、完了の通知が、先に送られた hook の報告より前に並ぶ。
    case notified(at: Date)
  }

  var state: String
  var message: Message?
  var stateChangedAt: Date
  var notified = Notified.nothing
  var ending: Ending?
}

extension AgentReport {
  var isRunning: Bool { state == "working" || state == "waiting" }

  var pendingQuestions: [AgentHookReport.Question] {
    if state == "waiting", case .text(let message)? = message { message.questions } else { [] }
  }

  mutating func reset() {
    state = "idle"
    ending = nil
    if case .state = notified { return }
    notified = .nothing
  }
}

extension AgentReport.Message {
  fileprivate var isFailure: Bool {
    if case .turnFailed = self { return true }
    return false
  }

  fileprivate var isFromTool: Bool {
    if case .text(let message) = self { return message.source == "tool" }
    return false
  }
}

extension AgentReport.Ending {
  fileprivate init?(after prior: Self?, _ hookReport: AgentHookReport, at date: Date) {
    guard AgentCatalog.profile(hookReport.agent)?.programStatus.decides == .hookGaps else {
      return nil
    }
    switch (hookReport.state, prior) {
    case ("working", _) where hookReport.completion != nil:
      self = .reported(
        hookReport.completion?.message.map { AgentMessage(text: $0, source: "tool") })
    case ("working", .notified(let end)?) where date <= end: self = .notified(at: end)
    case ("waiting", let prior?): self = prior
    default: return nil
    }
  }
}

extension AgentReport.Turn {
  fileprivate init(continuing report: AgentReport?) {
    if case .state(let turn)? = report?.notified {
      self = turn
      return
    }
    guard let report, case .text(let message)? = report.message else { return }
    switch report.state {
    case "waiting": question = message
    case "done": completion = AgentReport.Completion(message: message)
    default: break
    }
  }

  fileprivate func taking(
    _ hookReport: AgentHookReport, at date: Date, session: AgentSession, report: AgentReport
  ) -> AgentSlot {
    var (turn, session, report) = (self, session, report)
    let message = hookReport.agentMessage
    turn.question = hookReport.state == "waiting" ? message : nil
    if hookReport.state == "done" {
      if let endedAt {
        // 端末ホストが詰まると、完了の通知より前に送られた報告が、後に並ぶ。
        guard date <= endedAt else { return .live(session: session, report: report) }
        if report.message?.isFailure != true {
          session = session.updated(command: session.command, sessionId: hookReport.sessionId)
          report.message = message.map(AgentReport.Message.text)
        }
      }
      turn.completion = AgentReport.Completion(sessionId: hookReport.sessionId, message: message)
    } else if report.isRunning, !hasConversation,
      let sessionId = AgentSession.sanitized(hookReport.sessionId)
    {
      turn.hasConversation = true
      session = session.updated(command: session.command, sessionId: sessionId)
    }
    report.notified = .state(turn)
    return .live(session: session, report: report)
  }
}

extension AgentReport.Notified {
  // 待ちが終わってから、承認とすれ違った Notification フックは遅くて 1.43 秒、次の待ちの Notification フックは早くて 6.14 秒で届く（実測）。
  private static let crossingWindow: TimeInterval = 5

  fileprivate func outranks(_ hookReport: AgentHookReport, at date: Date) -> Bool {
    let isNotification = hookReport.messageSource == "notification"
    switch (self, hookReport.state) {
    case (.wait, "working"), (.wait, "done"): return true
    case (.wait, "waiting"): return isNotification || hookReport.message == nil
    // CLI は、hook の報告が受け取られるのを待たずに、待ちの始まりと終わりを通知することがある。
    case (.waitEnded(let end), "waiting"):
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
