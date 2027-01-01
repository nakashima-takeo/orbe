import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

struct KeptTab: Equatable {
  var tabId: Int?
  var workspaceId: UUID?
  var cwd: String?
  var openedByJob: Bool?
  var agent: AgentSession?
  var report: AgentReport?
  var run: AgentRun?
  var requests = RaisedRequests()

  var agentSlot: AgentSlot { agent.map { .live(session: $0, report: report) } ?? AgentSlot.none }

  func encoded(within limit: Int = ScreenMessage.keptLimit) throws -> Data {
    var fitting = self
    while true {
      let data = try JSONEncoder().encode(WireKeptTab(fitting))
      guard data.count > limit, fitting.shorten() else { return data }
    }
  }

  // 失うと困るものほど後に削る。会話の ID は、開き直したときの再開に使う。
  private mutating func shorten() -> Bool {
    if report?.dropQuestions() == true {
      return true
    } else if let message = report?.message {
      report?.message = message.shortened
    } else if report != nil {
      report = nil
    } else if !requests.isEmpty {
      requests = RaisedRequests()
    } else if cwd != nil {
      cwd = nil
    } else if agent != nil {
      agent = nil
    } else {
      return false
    }
    return true
  }
}

extension KeptTab {
  init(_ data: Data?, receivedAt: Date = Date()) {
    guard let wire = data.flatMap({ try? JSONDecoder().decode(WireKeptTab.self, from: $0) })
    else { return }
    tabId = wire.tab.flatMap { TabIdSequence.validIds.contains($0) ? $0 : nil }
    workspaceId = wire.workspace
    cwd = wire.cwd.flatMap { ReportedFolder.isUsable($0) ? $0 : nil }
    openedByJob = wire.openedByJob
    if let agent = wire.agent, AgentSession.isValidCommand(agent.command) {
      self.agent = AgentSession(command: agent.command, sessionId: agent.sessionId)
      report = wire.report?.value(receivedAt: receivedAt).validated(
        of: agent.command, receivedAt: receivedAt)
    }
    run = wire.run(with: report, receivedAt: receivedAt)
    requests = wire.requests?.value(receivedAt: receivedAt) ?? RaisedRequests()
  }
}

// 更新の前の Orbe が預けた値を、更新の後の Orbe が読むので、公開した後は、項目を足すことしかできない。
private struct WireKeptTab: Codable {
  private enum CodingKeys: String, CodingKey {
    case tab, workspace, cwd, openedByJob, agent, report, notifiedWorking, requests
  }

  let tab: Int?
  let workspace: UUID?
  let cwd: String?
  let openedByJob: Bool?
  let agent: WireAgent?
  let report: WireReport?
  let notifiedWorking: Bool?
  let requests: KeptRequests?

  init(_ value: KeptTab) {
    tab = value.tabId
    workspace = value.workspaceId
    cwd = value.cwd
    openedByJob = value.openedByJob
    agent = value.agent.map { WireAgent(command: $0.command, sessionId: $0.sessionId) }
    report = value.report.map { WireReport($0, run: value.run) }
    notifiedWorking = value.run?.phase == .working ? true : nil
    requests = value.requests.isEmpty ? nil : KeptRequests(value.requests)
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    tab = content.value(.tab, or: nil)
    workspace = content.value(.workspace, or: nil)
    cwd = content.value(.cwd, or: nil)
    openedByJob = content.value(.openedByJob, or: nil)
    agent = content.value(.agent, or: nil)
    report = content.value(.report, or: nil)
    notifiedWorking = content.value(.notifiedWorking, or: nil)
    requests = content.value(.requests, or: nil)
  }

  func run(with validReport: AgentReport?, receivedAt: Date) -> AgentRun? {
    let wait = validReport == nil ? nil : report?.notifiedWait
    if wait?.state == .waiting, validReport?.state == "waiting" { return AgentRun(phase: .waiting) }
    let waitEndedAt = wait?.endedAt(receivedAt: receivedAt)
    if notifiedWorking == true { return AgentRun(phase: .working, waitEndedAt: waitEndedAt) }
    return waitEndedAt.map { AgentRun(phase: .ended, waitEndedAt: $0) }
  }
}

private struct WireAgent: Codable {
  private enum CodingKeys: String, CodingKey {
    case command, sessionId
  }

  let command: String
  let sessionId: String?

  init(command: String, sessionId: String?) {
    self.command = command
    self.sessionId = sessionId
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    command = try content.decode(String.self, forKey: .command)
    sessionId = content.value(.sessionId, or: nil)
  }
}

private struct WireReport: Codable {
  private enum CodingKeys: String, CodingKey {
    case state, message, stateChangedAt, notifiedWait, turn, completion, hasLeftInput
  }

  let state: String
  let message: WireMessage?
  // 1970 年からの秒。
  let stateChangedAt: Double?
  let notifiedWait: WireKeptWait?
  let turn: WireTurn?
  let completion: WireCompletion?
  let hasLeftInput: Bool?

  init(_ value: AgentReport, run: AgentRun?) {
    state = value.state
    message = value.message.map(WireMessage.init)
    stateChangedAt = value.stateChangedAt.timeIntervalSince1970
    notifiedWait = run.flatMap(WireKeptWait.init)
    turn = value.turn.map(WireTurn.init)
    completion = value.heldEnd.map(WireCompletion.init)
    hasLeftInput = value.hasLeftInput ? true : nil
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    state = try content.decode(String.self, forKey: .state)
    message = content.value(.message, or: nil)
    stateChangedAt = content.value(.stateChangedAt, or: nil)
    notifiedWait = content.value(.notifiedWait, or: nil)
    turn = content.value(.turn, or: nil)
    completion = content.value(.completion, or: nil)
    hasLeftInput = content.value(.hasLeftInput, or: nil)
  }

  func value(receivedAt: Date) -> AgentReport {
    AgentReport(
      state: state, message: message?.value,
      stateChangedAt: stateChangedAt.map(Date.init(timeIntervalSince1970:)) ?? receivedAt,
      turn: turn?.value,
      heldEnd: completion?.heldEnd,
      hasLeftInput: hasLeftInput == true)
  }
}

private struct WireMessage: Codable {
  private enum CodingKeys: String, CodingKey {
    case text, source, failed, questions
  }

  let text: String?
  let source: String?
  // ターンの失敗。text は、その詳細。
  let failed: Bool?
  let questions: [AgentHookReport.Question]?

  init(_ value: AgentReport.Message) {
    switch value {
    case .text(let message): self.init(message)
    case .turnFailed(let detail): self.init(text: detail, failed: true)
    }
  }

  init(_ value: AgentMessage) {
    self.init(
      text: value.text, source: value.source,
      questions: value.questions.isEmpty ? nil : value.questions)
  }

  private init(
    text: String?, source: String? = nil, failed: Bool? = nil,
    questions: [AgentHookReport.Question]? = nil
  ) {
    (self.text, self.source, self.failed, self.questions) = (text, source, failed, questions)
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    text = content.value(.text, or: nil)
    source = content.value(.source, or: nil)
    failed = content.value(.failed, or: nil)
    questions = content.value(.questions, or: nil)
  }

  var value: AgentReport.Message? {
    failed == true ? .turnFailed(detail: text) : agentMessage.map(AgentReport.Message.text)
  }

  var agentMessage: AgentMessage? {
    text.map { AgentMessage(text: $0, source: source, questions: questions ?? []) }
  }
}

private struct WireTurn: Codable {
  private enum CodingKeys: String, CodingKey {
    case hasConversation, completion, question, endedAt
  }

  private let hasConversation: Bool
  private let completion: WireCompletion?
  private let question: WireMessage?
  // 1970 年からの秒。
  private let endedAt: Double?

  init(_ value: AgentReport.Turn) {
    hasConversation = value.hasConversation
    completion = value.completion.map(WireCompletion.init)
    question = value.question.map { WireMessage($0) }
    endedAt = value.endedAt?.timeIntervalSince1970
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    hasConversation = content.value(.hasConversation, or: false)
    completion = content.value(.completion, or: nil)
    question = content.value(.question, or: nil)
    endedAt = content.value(.endedAt, or: nil)
  }

  var value: AgentReport.Turn {
    AgentReport.Turn(
      hasConversation: hasConversation, completion: completion?.value,
      question: question?.agentMessage, endedAt: endedAt.map(Date.init(timeIntervalSince1970:)))
  }
}

private struct WireCompletion: Codable {
  private enum CodingKeys: String, CodingKey {
    case sessionId, message
  }

  private let sessionId: String?
  private let message: WireMessage?

  init(_ value: AgentReport.Completion) {
    sessionId = value.sessionId
    message = value.message.map { WireMessage($0) }
  }

  init(_ value: AgentReport.HeldEnd) {
    sessionId = nil
    message = value.message.map { WireMessage($0) }
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    sessionId = content.value(.sessionId, or: nil)
    message = content.value(.message, or: nil)
  }

  var value: AgentReport.Completion {
    AgentReport.Completion(sessionId: sessionId, message: message?.agentMessage)
  }

  var heldEnd: AgentReport.HeldEnd { AgentReport.HeldEnd(message: message?.value) }
}

extension AgentReport {
  fileprivate mutating func dropQuestions() -> Bool {
    var fitting = self
    if case .text(let message)? = message { fitting.message = .text(message.withoutQuestions) }
    fitting.turn?.question = turn?.question?.withoutQuestions
    let hadQuestions = fitting != self
    self = fitting
    return hadQuestions
  }
}

extension AgentMessage {
  fileprivate var withoutQuestions: AgentMessage { AgentMessage(text: text, source: source) }
}

extension AgentReport.Message {
  fileprivate var shortened: AgentReport.Message? {
    guard case .text(let message) = self else { return nil }
    let text = String(message.text.prefix(message.text.count / 2))
    return text.isEmpty ? nil : .text(AgentMessage(text: text, source: message.source))
  }
}

private struct WireKeptWait: Codable {
  private enum CodingKeys: String, CodingKey {
    case state, at
  }

  enum State: String, Codable {
    case waiting, ended
  }

  let state: State
  // 1970 年からの秒。
  private let at: Double?

  init?(_ value: AgentRun) {
    if value.phase == .waiting {
      state = .waiting
      at = nil
    } else if let waitEndedAt = value.waitEndedAt {
      state = .ended
      at = waitEndedAt.timeIntervalSince1970
    } else {
      return nil
    }
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    state = try content.decode(State.self, forKey: .state)
    at = content.value(.at, or: nil)
  }

  func endedAt(receivedAt: Date) -> Date? {
    guard state == .ended else { return nil }
    return AgentReport.time(at.map(Date.init(timeIntervalSince1970:)), receivedAt: receivedAt)
  }
}
