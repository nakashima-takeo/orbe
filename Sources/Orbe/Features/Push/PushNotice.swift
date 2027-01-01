import Foundation
import OrbeRemoteWire

struct PushNotice {
  let id: String
  let kind: PushSubject.Kind
  let stateChangedAt: RemoteTimestamp?
  let isConnectFailure: Bool
  let source: AttentionRow.Source
  let requestId: String?
  let isWatched: Bool
  let workspaceName: String
  let agent: String?
  let heading: String?
}

extension SessionController {
  @MainActor
  var pushNotices: [PushNotice] {
    attention.refresh()
    let requests = openRequests
    let watchedTab = attention.watchedTab
    let notices = attention.list.listRows.reversed().compactMap { row -> PushNotice? in
      switch row.source {
      case .tab(let id):
        store.listedTab(id: id).flatMap {
          PushNotice(row, in: $0, among: requests, isWatched: $0 === watchedTab)
        }
      case .job(let wait):
        JobNotice(wait).map { _ in
          PushNotice(
            row, of: wait, in: harnessHubRegistry.jobHub(for: wait.conversation.uuidString),
            among: requests,
            isWatched: watchedTab?.harnessBody?.conversationId == wait.conversation)
        }
      }
    }
    return notices.filter { $0.kind != .done } + notices.filter { $0.kind == .done }
  }
}

extension PushNotice {
  fileprivate init?(
    _ row: AttentionRow, in tab: WorkspaceTab, among requests: [OpenRequest], isWatched: Bool
  ) {
    let isDone = row.state == "done"
    let request = isDone ? nil : requests.first { $0.isAwaited(by: tab) }
    // 確認の始まりは、待ちの通知より遅れて届く。
    if !isDone, request == nil, tab.terminalBody != nil { return nil }
    let since = RemoteTimestamp(row.stateChangedAt)
    self.init(
      id: request?.id ?? "\(isDone ? "done" : "tab")-\(tab.id)-\(since.milliseconds)",
      kind: isDone ? .done : .waiting,
      stateChangedAt: isDone ? since : nil,
      isConnectFailure: isDone && tab.agentStatus?.message == .harness(.connectFailed),
      source: row.source, requestId: request?.id,
      isWatched: isWatched, workspaceName: row.workspaceName,
      agent: request?.agent ?? tab.agentName,
      heading: isDone ? nil : request?.heading ?? row.message)
  }

  @MainActor
  fileprivate init(
    _ row: AttentionRow, of wait: ConversationWait, in hub: HarnessHub?,
    among requests: [OpenRequest], isWatched: Bool
  ) {
    let request = requests.first { $0.isRaised(inConversation: wait.conversation) }
    self.init(
      id: request?.id ?? wait.id.uuidString, kind: .jobWaiting, stateChangedAt: nil,
      isConnectFailure: false,
      source: row.source,
      requestId: request?.id, isWatched: isWatched, workspaceName: row.workspaceName,
      agent: request?.agent ?? hub?.rootSession.kind.rawValue,
      heading: request?.heading ?? row.message)
  }
}

extension OpenRequest {
  fileprivate func isAwaited(by tab: WorkspaceTab) -> Bool {
    guard case .tab(tab.id) = owner else { return false }
    guard case .raised(let raised, _) = source, let body = tab.terminalBody else { return true }
    return body.agent.awaitedRequest?.id == raised.id
  }

  @MainActor
  fileprivate func isRaised(inConversation id: UUID) -> Bool {
    guard case .job = owner, case .harness(_, let hub) = source else { return false }
    return UUID(uuidString: hub.conversationId) == id
  }
}

extension PushNotice {
  private struct Limit {
    static let name = Limit(characters: 64, bytes: 256)
    static let heading = Limit(characters: 200, bytes: 800, ending: "…")

    let characters: Int
    let bytes: Int
    var ending = ""

    func clip(_ raw: String) -> String {
      let text = TextSanitizer.sanitizeTitle(raw, limit: .max)
      guard text.count > characters || text.utf8.count > bytes else { return text }
      var kept = text.prefix(characters - ending.count)
      while kept.utf8.count > bytes - ending.utf8.count { kept.removeLast() }
      return String(kept) + ending
    }
  }

  private static let storageTime: TimeInterval = 24 * 60 * 60

  func request(
    to destination: PushDestination, from macId: UUID, named macName: String, at date: Date,
    localization: LocalizationStore
  ) throws -> APNsRequest {
    let sealed = try SealedPushDetails(
      details(macName: macName), from: macId, to: destination.encryptionKey)
    let message = PushMessage(
      aps: presentation(localization),
      orbe: PushSubject(
        macId: macId, kind: kind, tabId: tabId, runId: wait?.run, requestId: requestId,
        details: sealed))
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return APNsRequest(
      destination: destination, collapseId: macId.bytes.base64URL + collapseSuffix,
      expiration: kind == .done ? 0 : Int((date + Self.storageTime).timeIntervalSince1970),
      body: try encoder.encode(message))
  }

  private var tabId: Int? {
    if case .tab(let id) = source { id } else { nil }
  }

  private var wait: ConversationWait? {
    if case .job(let wait) = source { wait } else { nil }
  }

  private var collapseSuffix: String {
    switch source {
    case .tab(let id): "-t\(id)"
    case .job(let wait): "-j\(wait.conversation.uuidString)"
    }
  }

  private func details(macName: String) -> PushDetails {
    PushDetails(
      macName: Limit.name.clip(macName), workspace: Limit.name.clip(workspaceName), agent: agent,
      job: wait.map {
        PushDetails.Job(jobId: Limit.name.clip($0.job.id), name: Limit.name.clip($0.name))
      },
      heading: heading.map(Limit.heading.clip), stateChangedAt: stateChangedAt)
  }

  private func presentation(_ localization: LocalizationStore) -> PushPresentation {
    let body: L10nKey =
      switch kind {
      case .waiting: .pushWaiting
      case .jobWaiting: .pushJobWaiting
      case .done: isConnectFailure ? .pushConnectFailed : .pushDone
      }
    return PushPresentation(
      body: localization.string(body), sound: kind == .done ? nil : "default",
      interruptionLevel: kind == .done ? .active : .timeSensitive)
  }
}
