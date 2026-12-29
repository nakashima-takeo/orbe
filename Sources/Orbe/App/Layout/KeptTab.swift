import Foundation
import OrbeTerminalWire

struct KeptTab: Equatable {
  var tabId: Int?
  var workspaceId: UUID?
  var cwd: String?
  var openedByJob: Bool?
  var agent: AgentSession?
  var report: AgentReport?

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
    if let message = report?.message {
      let text = String(message.text.prefix(message.text.count / 2))
      report?.message = text.isEmpty ? nil : AgentMessage(text: text, source: message.source)
    } else if report != nil {
      report = nil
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
  private static let cwdLimit = 4096

  init(_ data: Data?, receivedAt: Date = Date()) {
    guard let wire = data.flatMap({ try? JSONDecoder().decode(WireKeptTab.self, from: $0) })
    else { return }
    tabId = wire.tab.flatMap { TabIdSequence.validIds.contains($0) ? $0 : nil }
    workspaceId = wire.workspace
    cwd = wire.cwd.flatMap { Self.isUsable(cwd: $0) ? $0 : nil }
    openedByJob = wire.openedByJob
    guard let agent = wire.agent, AgentSession.isValidCommand(agent.command) else { return }
    self.agent = AgentSession(command: agent.command, sessionId: agent.sessionId)
    report = wire.report?.value(receivedAt: receivedAt).validated(receivedAt: receivedAt)
  }

  // 端末ホストには、Orbe 以外のプログラムも預けられる。cwd は、ほかのプログラムの引数にもなる。
  private static func isUsable(cwd: String) -> Bool {
    cwd.hasPrefix("/") && cwd.utf8.count <= cwdLimit
      && cwd.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }
  }
}

// 更新の前の Orbe が預けた値を、更新の後の Orbe が読むので、公開した後は、項目を足すことしかできない。
private struct WireKeptTab: Codable {
  private enum CodingKeys: String, CodingKey {
    case tab, workspace, cwd, openedByJob, agent, report
  }

  let tab: Int?
  let workspace: UUID?
  let cwd: String?
  let openedByJob: Bool?
  let agent: WireAgent?
  let report: WireReport?

  init(_ value: KeptTab) {
    tab = value.tabId
    workspace = value.workspaceId
    cwd = value.cwd
    openedByJob = value.openedByJob
    agent = value.agent.map { WireAgent(command: $0.command, sessionId: $0.sessionId) }
    report = value.report.map(WireReport.init)
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    tab = content.value(.tab, or: nil)
    workspace = content.value(.workspace, or: nil)
    cwd = content.value(.cwd, or: nil)
    openedByJob = content.value(.openedByJob, or: nil)
    agent = content.value(.agent, or: nil)
    report = content.value(.report, or: nil)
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
    case state, message, stateChangedAt, notifiedWait
  }

  let state: String
  let message: WireMessage?
  // 1970 年からの秒。
  let stateChangedAt: Double?
  let notifiedWait: WireKeptWait?

  init(_ value: AgentReport) {
    state = value.state
    message = value.message.map { WireMessage(text: $0.text, source: $0.source) }
    stateChangedAt = value.stateChangedAt.timeIntervalSince1970
    notifiedWait = WireKeptWait(value.notifiedWait)
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    state = try content.decode(String.self, forKey: .state)
    message = content.value(.message, or: nil)
    stateChangedAt = content.value(.stateChangedAt, or: nil)
    notifiedWait = content.value(.notifiedWait, or: nil)
  }

  func value(receivedAt: Date) -> AgentReport {
    AgentReport(
      state: state, message: message.map { AgentMessage(text: $0.text, source: $0.source) },
      stateChangedAt: stateChangedAt.map(Date.init(timeIntervalSince1970:)) ?? receivedAt,
      notifiedWait: notifiedWait?.value(receivedAt: receivedAt) ?? .none)
  }
}

private struct WireMessage: Codable {
  private enum CodingKeys: String, CodingKey {
    case text, source
  }

  let text: String
  let source: String?

  init(text: String, source: String?) {
    self.text = text
    self.source = source
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    text = try content.decode(String.self, forKey: .text)
    source = content.value(.source, or: nil)
  }
}

private struct WireKeptWait: Codable {
  private enum CodingKeys: String, CodingKey {
    case state, at
  }

  private enum State: String, Codable {
    case waiting, ended
  }

  private let state: State
  // 1970 年からの秒。
  private let at: Double?

  init?(_ value: AgentReport.NotifiedWait) {
    switch value {
    case .none: return nil
    case .waiting:
      state = .waiting
      at = nil
    case .ended(let end):
      state = .ended
      at = end.timeIntervalSince1970
    }
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    state = try content.decode(State.self, forKey: .state)
    at = content.value(.at, or: nil)
  }

  func value(receivedAt: Date) -> AgentReport.NotifiedWait {
    switch state {
    case .waiting: .waiting
    case .ended: .ended(at: at.map(Date.init(timeIntervalSince1970:)) ?? receivedAt)
    }
  }
}
