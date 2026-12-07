import Foundation
import OrbeSessionLog

/// ⇧⌘T 一覧の 1 件（値型 snapshot）。端末セッションとハーネス会話を直和 `Kind` で統合する。
struct ClosedAgentItem: Equatable {
  enum Kind: Equatable {
    case terminal(sessionId: String, command: String)
    case harness(conversationId: UUID, rootKind: HarnessAgentKind)
  }

  let kind: Kind
  let cwd: String
  /// 閉じた時点の workspace の rootPath（行の cwd を root 相対で出す基点）。
  let rootPath: String
  /// 閉じた時点の表示タイトル。無ければ行はタブバーの空タイトルと同じ既定語で出す。
  let title: String?
  let closedAt: Date
  let origin: SessionEvent.CloseOrigin

  /// パレット再読込時の選択追跡錨。
  var anchorKey: String {
    switch kind {
    case .terminal(let sessionId, _): "terminal:\(sessionId)"
    case .harness(let conversationId, _): "harness:\(conversationId.uuidString)"
    }
  }

  func agentLabel(l10n: LocalizationStore) -> String {
    switch kind {
    case .terminal(_, let command):
      command
    case .harness(_, let rootKind):
      "\(l10n.string(.harnessAgentName)) · \(rootKind.rawValue)"
    }
  }
}

/// 端末セッションログ＋ハーネス会話 DB → ⇧⌘T 一覧の導出（pure）。
enum ClosedAgentsSnapshot {
  static func items(
    events: [SessionEvent],
    present: Set<String>,
    closedConversations: [HarnessConversationSummary] = [],
    openConversationIds: Set<String> = [],
    workspaceId: UUID? = nil,
    rootPath: String
  ) -> [ClosedAgentItem] {
    let terminalItems = SessionLogQuery.closedNotPresent(events: events, present: present)
      .reversed()
      .filter { $0.workspace.rootPath == rootPath }
      .compactMap(terminalItem)
    let harnessItems = closedConversations.compactMap { summary in
      harnessItem(
        summary,
        openConversationIds: openConversationIds,
        workspaceId: workspaceId,
        rootPath: rootPath)
    }
    return (terminalItems + harnessItems).sorted { lhs, rhs in
      if lhs.closedAt != rhs.closedAt { return lhs.closedAt > rhs.closedAt }
      return lhs.anchorKey > rhs.anchorKey
    }
  }

  private static func terminalItem(_ event: SessionEvent) -> ClosedAgentItem? {
    guard let origin = event.closeOrigin else { return nil }
    return ClosedAgentItem(
      kind: .terminal(sessionId: event.sessionId, command: event.agent.command),
      cwd: event.cwd,
      rootPath: event.workspace.rootPath,
      title: event.closeTitle,
      closedAt: event.ts,
      origin: origin)
  }

  private static func harnessItem(
    _ summary: HarnessConversationSummary,
    openConversationIds: Set<String>,
    workspaceId: UUID?,
    rootPath: String
  ) -> ClosedAgentItem? {
    guard let closure = summary.closure,
      let conversationId = UUID(uuidString: summary.id)
    else { return nil }
    let canonicalId = conversationId.uuidString
    guard !openConversationIds.contains(canonicalId),
      summary.workspaceId == workspaceId || summary.workspaceRootPath == rootPath
    else { return nil }
    let title = closure.title ?? (summary.title.isEmpty ? nil : summary.title)
    return ClosedAgentItem(
      kind: .harness(conversationId: conversationId, rootKind: summary.rootKind),
      cwd: summary.cwd,
      rootPath: summary.workspaceRootPath,
      title: title,
      closedAt: closure.closedAt,
      origin: closure.origin)
  }
}
