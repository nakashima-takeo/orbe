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
  mutating func apply(
    _ report: TerminalReport, run: inout AgentRun?, receivedAt: Date
  ) -> Applied? {
    switch report {
    case .hook(let bytes):
      guard let report = AgentHookReport(bytes)?.validated else { return nil }
      let date = AgentReport.time(report.reportedAt, receivedAt: receivedAt)
      let returnedToShellAt = self.report?.returnedToShellAt
      let hasChangedState = apply(report, during: run, at: date)
      // シェルに戻る直前に送られた報告が、後から届くことがある。
      setReturnedToShell(at: returnedToShellAt.flatMap { date <= $0 ? $0 : nil })
      return Applied(
        hasChangedState: hasChangedState, date: date, reason: report.reason,
        exchange: ExchangeReport(report))
    case .programStatus(let status, let reportedAt):
      let date = AgentReport.time(reportedAt, receivedAt: receivedAt)
      let hasChangedState = apply(status.validated, run: &run, at: date)
      return Applied(
        hasChangedState: hasChangedState, date: date,
        exchange: ExchangeReport(status, appliedTo: self))
    case .commandEnd(let reportedAt):
      let date = AgentReport.time(reportedAt, receivedAt: receivedAt)
      return Applied(hasChangedState: endCommand(run: &run, at: date), date: date)
    }
  }

  // 状態が変わったかを返す。
  private mutating func apply(
    _ hookReport: AgentHookReport, during run: AgentRun?, at date: Date
  ) -> Bool {
    if isDormant { return false }
    if hookReport.state == AgentHookReport.clearedState {
      let hadAgent = self != .none
      self = .none
      return hadAgent
    }
    if case .live(let session, let report?) = self, session.command == hookReport.agent,
      let turn = report.turn
    {
      self = turn.taking(hookReport, at: date, session: session, report: report)
      return false
    }
    let ownReport = hookReport.agent == session?.command ? report : nil
    let session =
      session?.updated(command: hookReport.agent, sessionId: hookReport.sessionId)
      ?? AgentSession(command: hookReport.agent, sessionId: hookReport.sessionId)
    let run = hookReport.followsRun ? run : nil
    let (hookReport, heldEnd) = hookReport.settled(after: ownReport, during: run, at: date)
    if var ownReport, run?.outranks(hookReport, at: date) == true {
      ownReport.heldEnd = heldEnd
      self = .live(session: session, report: ownReport)
      return false
    }
    let message = hookReport.agentMessage.map(AgentReport.Message.text)
    guard let prior = report, prior.state == hookReport.state else {
      self = .live(
        session: session,
        report: AgentReport(
          state: hookReport.state, message: message, stateChangedAt: date, heldEnd: heldEnd))
      return true
    }
    let keepsMessage = hookReport.messageSource != "tool" && prior.message?.isFromTool == true
    self = .live(
      session: session,
      report: AgentReport(
        state: prior.state, message: keepsMessage ? prior.message : message,
        stateChangedAt: prior.stateChangedAt, heldEnd: heldEnd))
    return false
  }

  private mutating func endCommand(run: inout AgentRun?, at date: Date) -> Bool {
    if case .live(let session, let prior?) = self, prior.turn != nil {
      self = .live(session: session, report: nil)
      return true
    }
    let hasChangedState = loseRun(&run, at: date)
    setReturnedToShell(at: date)
    return hasChangedState
  }

  private mutating func apply(
    _ status: ProgramStatus, run: inout AgentRun?, at date: Date
  ) -> Bool {
    if isDormant { return false }
    // clear は送り主を名乗らない。
    if status.state == .clear { return loseRun(&run, at: date) }
    guard let sender = AgentCatalog.profiles.first(where: { $0.programStatus.app == status.app })
    else { return false }
    switch sender.programStatus.decides {
    case .hookGaps:
      let wasWaiting = run?.phase == .waiting
      run = AgentRun(status.state, after: run, at: date)
      guard session?.command == sender.command else { return false }
      setReturnedToShell(at: nil)
      return follow(status, wasWaiting: wasWaiting, at: date)
    case .state:
      if status.state == .working, self == .none { return false }
      return applyState(status, of: sender.command, at: date)
    }
  }

  // CLI は、会話を背景へ移すときにも clear を通知し、その会話の hook の報告は、その後も同じタブに届く。
  private mutating func loseRun(_ run: inout AgentRun?, at date: Date) -> Bool {
    guard let prior = run, prior.isOngoing else { return false }
    run = AgentRun(.clear, after: prior, at: date)
    return prior.phase == .waiting && endWait(as: "idle", at: date)
  }

  private mutating func follow(
    _ status: ProgramStatus, wasWaiting: Bool, at date: Date
  ) -> Bool {
    guard case .live(let session, var prior?) = self else { return false }
    let heldEnd = prior.heldEnd
    if status.state == .blocked { return startWait(status, at: date) }
    if status.state == .working {
      return wasWaiting && endWait(as: "working", keeping: heldEnd, at: date)
    }
    prior.heldEnd = nil
    self = .live(session: session, report: prior)
    switch (status.state, heldEnd) {
    case (.idle, _): return prior.isRunning && change(to: "idle", at: date)
    case (.done, let end?): return change(to: "done", saying: end.message, at: date)
    // 預かったのが応答なら使わない。エラーになったのはその後の応答で、エラーの文は、続けて届く hook の報告が運ぶ。
    case (.error, let end?) where !end.hasResponse:
      return change(to: "done", saying: end.message, at: date)
    default: return wasWaiting && endWait(as: "idle", at: date)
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
        stateChangedAt: ongoing?.stateChangedAt ?? date, heldEnd: prior.heldEnd))
    return ongoing == nil
  }

  private mutating func endWait(
    as state: String, keeping heldEnd: AgentReport.HeldEnd? = nil, at date: Date
  ) -> Bool {
    report?.state == "waiting" && change(to: state, keeping: heldEnd, at: date)
  }

  private mutating func change(
    to state: String, saying message: AgentMessage? = nil,
    keeping heldEnd: AgentReport.HeldEnd? = nil, at date: Date
  ) -> Bool {
    guard case .live(let session, let prior?) = self, prior.state != state else { return false }
    self = .live(
      session: session,
      report: AgentReport(
        state: state, message: message.map(AgentReport.Message.text), stateChangedAt: date,
        heldEnd: heldEnd))
    return true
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
        turn: turn))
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

  fileprivate var followsRun: Bool {
    AgentCatalog.profile(agent)?.programStatus.decides == .hookGaps
  }

  // CLI が実行中と通知している間は、応答が終わっても、足した指示や、ほかの Stop フックで続くことがある。
  fileprivate func settled(
    after prior: AgentReport?, during run: AgentRun?, at date: Date
  ) -> (AgentHookReport, AgentReport.HeldEnd?) {
    guard followsRun else { return (self, nil) }
    let isOngoing = run?.isOngoing == true
    guard state == "done" || completion != nil else {
      return (self, state == "waiting" || state == "idle" && isOngoing ? prior?.heldEnd : nil)
    }
    let message =
      completion == nil
      ? agentMessage : completion?.message.map { AgentMessage(text: $0, source: "tool") }
    let holds =
      isOngoing && prior?.isRunning == true
      || completion != nil && run?.hasEnded(since: date) != true
    var report = self
    (report.state, report.completion) = (holds ? "working" : "done", nil)
    (report.message, report.messageSource) = holds ? (nil, nil) : (message?.text, message?.source)
    return (
      report, holds ? AgentReport.HeldEnd(message: message, hasResponse: response != nil) : nil
    )
  }
}

struct AgentReport: Equatable {
  enum Message: Equatable {
    case text(AgentMessage)
    case turnFailed(detail: String?)
  }

  struct HeldEnd: Equatable {
    var message: AgentMessage?
    // API のエラーで終わったターンの報告は、応答を持たない。
    var hasResponse: Bool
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

  var state: String
  var message: Message?
  var stateChangedAt: Date
  var turn: Turn?
  var heldEnd: HeldEnd?
  var returnedToShellAt: Date?
}

extension AgentReport {
  var isRunning: Bool { state == "working" || state == "waiting" }

  var pendingQuestions: [AgentHookReport.Question] {
    if state == "waiting", case .text(let message)? = message { message.questions } else { [] }
  }

  mutating func reset() {
    state = "idle"
    heldEnd = nil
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

extension AgentReport.Turn {
  fileprivate init(continuing report: AgentReport?) {
    if let turn = report?.turn {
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
    report.turn = turn
    return .live(session: session, report: report)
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
