import Foundation
import OrbeSessionLog

final class ClosedAgentRecords {
  struct Request {
    let agent: SessionEvent.Agent
    let cwd: String

    init(_ event: SessionEvent) {
      agent = event.agent
      cwd = event.cwd
    }
  }

  private struct HarnessMessages {
    let updatedAt: Date
    let lookup: AgentRecordLookup<SentMessages>
  }

  private(set) var isLoaded = false
  private var records: [SessionEvent.Agent: AgentConversationRecord] = [:]
  private var harnessMessages: [String: HarnessMessages] = [:]
  private let queue = DispatchQueue(label: "dev.orbe.closed-agent-records", qos: .userInitiated)
  private let reader: ClosedAgentRecordReader
  private let onChange: () -> Void

  init(roots: AgentRecordRoots = .current(), onChange: @escaping () -> Void) {
    reader = ClosedAgentRecordReader(roots: roots)
    self.onChange = onChange
  }

  func load(_ requests: [Request]) {
    guard !requests.isEmpty else {
      isLoaded = true
      return
    }
    read(requests) { [weak self] in self?.isLoaded = true }
  }

  func refresh(_ requests: [Request]) {
    guard !requests.isEmpty else { return }
    read(requests)
  }

  func record(of agent: SessionEvent.Agent) -> AgentConversationRecord {
    records[agent] ?? .unavailable
  }

  func sentMessages(
    of conversation: HarnessConversationSummary, read: () -> AgentRecordLookup<SentMessages>
  ) -> AgentRecordLookup<SentMessages> {
    if let known = harnessMessages[conversation.id], known.updatedAt == conversation.updatedAt {
      return known.lookup
    }
    let lookup = read()
    harnessMessages[conversation.id] =
      lookup == .unavailable
      ? nil : HarnessMessages(updatedAt: conversation.updatedAt, lookup: lookup)
    return lookup
  }

  private func read(_ requests: [Request], completion: @escaping () -> Void = {}) {
    queue.async { [weak self, reader] in
      let found = requests.map { ($0.agent, reader.read($0)) }
      DispatchQueue.main.async { self?.receive(found, completion: completion) }
    }
  }

  private func receive(
    _ found: [(SessionEvent.Agent, AgentConversationRecord)], completion: () -> Void
  ) {
    let wasLoaded = isLoaded
    var changed = false
    for (agent, record) in found where records.updateValue(record, forKey: agent) != record {
      changed = true
    }
    completion()
    if changed || isLoaded != wasLoaded { onChange() }
  }
}

private final class ClosedAgentRecordReader {
  private let titles: AgentSessionTitleReader
  private let messages: AgentSentMessageReader

  init(roots: AgentRecordRoots) {
    titles = AgentSessionTitleReader(roots: roots, searchesWholeClaudeRecord: true)
    messages = AgentSentMessageReader(roots: roots, claudeLocator: titles.claudeLocator)
  }

  func read(_ request: ClosedAgentRecords.Request) -> AgentConversationRecord {
    autoreleasepool {
      let agent = request.agent
      return AgentConversationRecord(
        title: titles.lookup(
          command: agent.command, sessionId: agent.sessionId, cwdHints: [request.cwd]),
        sentMessages: messages.lookup(
          command: agent.command, sessionId: agent.sessionId, cwdHints: [request.cwd]))
    }
  }
}
