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

  mutating func updateReport(_ update: (inout AgentReport) -> Void) {
    guard case .live(let session, .some(var report)) = self else { return }
    update(&report)
    self = .live(session: session, report: report)
  }

  struct Applied {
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
      apply(report, during: run, at: date)
      return Applied(date: date, reason: report.reason, exchange: ExchangeReport(report))
    case .programStatus(let status, let reportedAt):
      let date = AgentReport.time(reportedAt, receivedAt: receivedAt)
      apply(status.validated, run: &run, at: date)
      return Applied(date: date, exchange: ExchangeReport(status, appliedTo: self))
    case .commandEnd(let reportedAt):
      let date = AgentReport.time(reportedAt, receivedAt: receivedAt)
      endCommand(run: &run, at: date)
      return Applied(date: date)
    }
  }

  private mutating func apply(
    _ hookReport: AgentHookReport, during run: AgentRun?, at date: Date
  ) {
    if isDormant { return }
    if hookReport.state == AgentHookReport.clearedState {
      self = .none
      return
    }
    if case .live(let session, let report?) = self, session.command == hookReport.agent,
      let turn = report.turn
    {
      self = turn.taking(hookReport, at: date, session: session, report: report)
      return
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
      return
    }
    let message = hookReport.reportMessage
    let hasLeftInput = ownReport?.hasLeftInput == true
    guard let prior = report, prior.state == hookReport.state else {
      self = .live(
        session: session,
        report: AgentReport(
          state: hookReport.state, message: message, stateChangedAt: date, heldEnd: heldEnd,
          hasLeftInput: hasLeftInput))
      return
    }
    let keepsMessage =
      !hookReport.hasFailed && hookReport.messageSource != "tool"
      && prior.message?.isFromTool == true
    self = .live(
      session: session,
      report: AgentReport(
        state: prior.state, message: keepsMessage ? prior.message : message,
        stateChangedAt: prior.stateChangedAt, heldEnd: heldEnd,
        hasLeftInput: hasLeftInput))
  }

  private mutating func endCommand(run: inout AgentRun?, at date: Date) {
    if case .live(let session, let prior?) = self, prior.turn != nil {
      self = .live(session: session, report: nil)
    } else {
      loseRun(&run, at: date)
    }
  }

  private mutating func apply(_ status: ProgramStatus, run: inout AgentRun?, at date: Date) {
    if isDormant { return }
    // clear は送り主を名乗らない。
    if status.state == .clear { return loseRun(&run, at: date) }
    guard let sender = AgentCatalog.profiles.first(where: { $0.programStatus.app == status.app })
    else { return }
    switch sender.programStatus.decides {
    case .hookGaps:
      let wasWaiting = run?.phase == .waiting
      run = AgentRun(status.state, after: run, at: date)
      guard session?.command == sender.command else { return }
      setLeftInput(false)
      follow(status, wasWaiting: wasWaiting, at: date)
    case .state:
      if status.state == .working, self == .none { return }
      applyState(status, of: sender.command, at: date)
    }
  }

  // CLI は、会話を背景へ移すときにも clear を通知し、その会話の hook の報告は、その後も同じタブに届く。
  private mutating func loseRun(_ run: inout AgentRun?, at date: Date) {
    defer { setLeftInput(true) }
    guard let prior = run, prior.isOngoing else { return }
    run = AgentRun(.clear, after: prior, at: date)
    if prior.phase == .waiting { endWait(as: "idle", at: date) }
  }

  private mutating func follow(_ status: ProgramStatus, wasWaiting: Bool, at date: Date) {
    guard case .live(let session, var prior?) = self else { return }
    let heldEnd = prior.heldEnd
    if status.state == .blocked { return startWait(status, at: date) }
    if status.state == .working {
      if wasWaiting { endWait(as: "working", keeping: heldEnd, at: date) }
      return
    }
    prior.heldEnd = nil
    self = .live(session: session, report: prior)
    switch (status.state, heldEnd) {
    case (.idle, _): if prior.isRunning { change(to: "idle", at: date) }
    case (.done, let end?): change(to: "done", saying: end.message, at: date)
    // 預かったのが応答なら使わない。エラーになったのはその後の応答で、エラーの文は、続けて届く hook の報告が運ぶ。
    case (.error, let end?) where end.message?.isFailure == true:
      change(to: "done", saying: end.message, at: date)
    default: if wasWaiting { endWait(as: "idle", at: date) }
    }
  }

  private mutating func startWait(_ status: ProgramStatus, at date: Date) {
    guard case .live(let session, let prior?) = self else { return }
    let ongoing = prior.state == "waiting" ? prior : nil
    let keepsMessage = status.kind == .question && ongoing?.message?.isFromTool == true
    self = .live(
      session: session,
      report: AgentReport(
        state: "waiting", message: keepsMessage ? ongoing?.message : status.reportMessage,
        stateChangedAt: ongoing?.stateChangedAt ?? date, heldEnd: prior.heldEnd))
  }

  private mutating func endWait(
    as state: String, keeping heldEnd: AgentReport.HeldEnd? = nil, at date: Date
  ) {
    if report?.state == "waiting" { change(to: state, keeping: heldEnd, at: date) }
  }

  private mutating func change(
    to state: String, saying message: AgentReport.Message? = nil,
    keeping heldEnd: AgentReport.HeldEnd? = nil, at date: Date
  ) {
    guard case .live(let session, let prior?) = self, prior.state != state else { return }
    self = .live(
      session: session,
      report: AgentReport(
        state: state, message: message, stateChangedAt: date, heldEnd: heldEnd))
  }

  private mutating func applyState(_ status: ProgramStatus, of command: String, at date: Date) {
    let current = session?.command == command ? self : .none
    var session = current.session ?? AgentSession(command: command, sessionId: nil)
    let prior = current.report
    var turn = AgentReport.Turn(continuing: prior)
    // CLI は、同じ完了を送り直すことがある。
    if status.endsTurn, turn.endedAt != nil, prior?.state == "idle" { return }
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
      return
    }
    turn.endedAt = status.endsTurn ? turn.endedAt ?? date : nil
    let ongoing = prior?.state == state ? prior : nil
    self = .live(
      session: session,
      report: AgentReport(
        state: state, message: message, stateChangedAt: ongoing?.stateChangedAt ?? date,
        turn: turn))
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

  fileprivate var reportMessage: AgentReport.Message? {
    hasFailed ? .turnFailed(detail: message) : agentMessage.map(AgentReport.Message.text)
  }

  var followsRun: Bool {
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
    var report = self
    if let completion {
      report.message = completion.message
      report.messageSource = completion.message.map { _ in "tool" }
    }
    let holds =
      isOngoing && prior?.isRunning == true
      || completion != nil && run?.hasEnded(since: date) != true
    (report.state, report.completion) = ("done", nil)
    guard holds else { return (report, nil) }
    let heldEnd = AgentReport.HeldEnd(message: report.reportMessage)
    report.state = "working"
    (report.message, report.messageSource, report.hasFailed) = (nil, nil, false)
    return (report, heldEnd)
  }
}

struct AgentReport: Equatable {
  enum Message: Equatable {
    case text(AgentMessage)
    case turnFailed(detail: String?)
  }

  struct HeldEnd: Equatable {
    var message: Message?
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
  var hasLeftInput = false
}

extension AgentReport {
  var isRunning: Bool { state == "working" || state == "waiting" }

  var hasFailed: Bool { state == "done" && message?.isFailure == true }

  var hasSucceeded: Bool { state == "done" && !hasFailed }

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
