import Foundation
import OrbeSessionLog

struct ClosedAgentItem: Equatable {
  enum Kind: Equatable {
    case terminal(sessionId: String, command: String)
    case harness(conversationId: UUID, rootKind: HarnessAgentKind)
  }

  let kind: Kind
  let cwd: String
  let title: String?
  let sentMessages: SentMessages?
  let titleAtClose: String?
  let isInWorkspaceFolder: Bool
  let closedAt: Date

  var anchorKey: String {
    switch kind {
    case .terminal(let sessionId, _): "terminal:\(sessionId)"
    case .harness(let conversationId, _): "harness:\(conversationId.uuidString)"
    }
  }

  var cliName: String {
    switch kind {
    case .terminal(_, let command): command
    case .harness(_, let rootKind): rootKind.rawValue
    }
  }

  var heading: String {
    title ?? sentMessages?.first.text ?? titleAtClose ?? TabTitle.fallback
  }

  var folderName: String? {
    isInWorkspaceFolder ? nil : (cwd as NSString).lastPathComponent
  }

  var folderPath: String? {
    isInWorkspaceFolder ? nil : (cwd as NSString).abbreviatingWithTildeInPath
  }
}

struct ClosedAgentsSnapshot {
  let events: [SessionEvent]
  let present: Set<String>
  var closedConversations: [HarnessConversationSummary] = []
  var openConversationIds: Set<UUID> = []
  var workspaceId: UUID?
  let rootPath: String

  var closedEvents: [SessionEvent] {
    SessionLogQuery.closedNotPresent(events: events, present: present)
      .filter { $0.workspace.rootPath == rootPath }
  }

  func items(
    record: (SessionEvent.Agent) -> AgentConversationRecord,
    sentMessages: (HarnessConversationSummary) -> AgentRecordLookup<SentMessages>
  ) -> [ClosedAgentItem] {
    let terminals = closedEvents.compactMap { event in
      item(
        kind: .terminal(sessionId: event.sessionId, command: event.agent.command),
        cwd: event.cwd, record: record(event.agent), titleAtClose: event.closeTitle,
        closedAt: event.ts)
    }
    let conversations = closedConversations.compactMap { summary -> ClosedAgentItem? in
      guard let closure = summary.closure, let id = UUID(uuidString: summary.id),
        !openConversationIds.contains(id),
        summary.workspaceId == workspaceId || summary.workspaceRootPath == rootPath
      else { return nil }
      return item(
        kind: .harness(conversationId: id, rootKind: summary.rootKind), cwd: summary.cwd,
        record: AgentConversationRecord(title: .absent, sentMessages: sentMessages(summary)),
        titleAtClose: closure.title ?? (summary.title.isEmpty ? nil : summary.title),
        closedAt: closure.closedAt)
    }
    return (terminals + conversations).sorted { lhs, rhs in
      if lhs.closedAt != rhs.closedAt { return lhs.closedAt > rhs.closedAt }
      return lhs.anchorKey > rhs.anchorKey
    }
  }

  private func item(
    kind: ClosedAgentItem.Kind, cwd: String, record: AgentConversationRecord,
    titleAtClose: String?, closedAt: Date
  ) -> ClosedAgentItem? {
    if record.title == .absent, record.sentMessages == .absent { return nil }
    return ClosedAgentItem(
      kind: kind, cwd: cwd, title: record.title.value, sentMessages: record.sentMessages.value,
      titleAtClose: titleAtClose, isInWorkspaceFolder: trimSlash(cwd) == trimSlash(rootPath),
      closedAt: closedAt)
  }

  private func trimSlash(_ path: String) -> Substring {
    path.count > 1 && path.hasSuffix("/") ? path.dropLast() : path[...]
  }
}
