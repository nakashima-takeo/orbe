import Foundation
import OrbeSessionLog
import OrbeTerminalWire

struct LastExchange: Equatable {
  enum Relation: String {
    case earlier, undecided, answer
  }

  var prompt: Passage?
  var response: Passage?
  var relation = Relation.earlier
  var promptTurn: String?
  var latestTurn: String?
  var isPromptAddedToRunningTurn = false
}

struct ExchangeReport {
  enum Content {
    case hook(turn: String?, prompt: Passage?, response: Passage?)
    case turnEnd(isCompleted: Bool)
  }

  let conversation: SessionEvent.Agent
  let content: Content
}

extension LastExchange {
  mutating func apply(_ content: ExchangeReport.Content) {
    switch content {
    case .hook(let turn, let prompt, let response):
      if let prompt { replacePrompt(with: prompt, turn: turn) }
      if let response { replaceResponse(with: response, turn: turn) }
      if let turn { latestTurn = turn }
    case .turnEnd(let isCompleted):
      if relation == .undecided { relation = isCompleted ? .answer : .earlier }
      isPromptAddedToRunningTurn = false
    }
  }

  private mutating func replacePrompt(with prompt: Passage, turn: String?) {
    // 端末ホストは、反映の途中で終わった Orbe に渡した報告を、もう一度渡す。
    let isRepeated = prompt == self.prompt && turn == promptTurn
    if !isRepeated, turn != nil, turn == latestTurn { isPromptAddedToRunningTurn = true }
    (self.prompt, promptTurn, relation) = (prompt, turn, .earlier)
  }

  private mutating func replaceResponse(with response: Passage, turn: String?) {
    self.response = response
    guard prompt != nil else { return }
    // claude は、足した指示を実行中のターンで取り込むことも、次のターンに回すこともあり、応答の報告からは見分けられない。
    if isPromptAddedToRunningTurn, turn != nil, turn == promptTurn {
      relation = .undecided
    } else {
      relation = .answer
      isPromptAddedToRunningTurn = false
    }
  }
}

extension ExchangeReport {
  init?(_ report: AgentHookReport) {
    guard report.turnId != nil || report.prompt != nil || report.response != nil,
      let sessionId = report.sessionId,
      let conversation = SessionEvent.Agent(command: report.agent, sessionId: sessionId)
    else { return nil }
    self.conversation = conversation
    content = .hook(turn: report.turnId, prompt: report.prompt, response: report.response)
  }

  init?(_ status: ProgramStatus, appliedTo slot: AgentSlot) {
    guard let conversation = slot.identity, let app = status.app,
      AgentCatalog.profile(conversation.command)?.programStatus.app == app
    else { return nil }
    self.conversation = conversation
    switch status.state {
    case .done: content = .turnEnd(isCompleted: true)
    case .idle, .error: content = .turnEnd(isCompleted: false)
    case .working, .blocked, .clear: return nil
    }
  }
}
