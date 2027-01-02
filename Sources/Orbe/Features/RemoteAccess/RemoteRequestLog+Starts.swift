import Foundation
import OrbeRemoteWire

extension RemoteRequestLog {
  nonisolated static let startVerb = "start_conversation"

  struct Start: Codable {
    let workspaceId: UUID
    let agent: String
    let source: String?
    let promptExcerpt: String?
    var title: String?
    let startedAt: RemoteTimestamp

    init(_ request: StartConversationRequest, at date: Date) {
      workspaceId = request.workspaceId
      agent = request.agent
      source = request.source
      promptExcerpt = request.prompt.split(whereSeparator: \.isNewline)
        .lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        .map { String($0.prefix(Self.excerptLimit)) }
      startedAt = RemoteTimestamp(date)
    }

    var number: Int? {
      if case .item(_, let number)? = source.flatMap(WorktreeStartSource.init(id:)) {
        number
      } else {
        nil
      }
    }

    private static let excerptLimit = 100
  }

  var startIds: Set<UUID> {
    Set(entries.lazy.filter { $0.start != nil }.map(\.key.requestId))
  }

  func addStarts(to state: RemoteState) -> RemoteState {
    let opened = entries.compactMap { entry in
      entry.startReply?.tabId.map { ($0, entry.key.requestId) }
    }
    let startIds = Dictionary(opened, uniquingKeysWith: { $1 })
    return RemoteState(
      workspaces: state.workspaces,
      tabs: state.tabs.map {
        var tab = $0
        tab.startId = startIds[tab.tabId]
        return tab
      }, requests: state.requests,
      starts: entries.compactMap { entry in entry.start.map { row(of: $0, in: entry) } })
  }

  private func row(of start: Start, in entry: Entry) -> RemoteState.Start {
    let reply = isRunning(entry.key) ? nil : entry.startReply
    let state = isRunning(entry.key) ? "starting" : (reply?.outcome.rawValue ?? "unknown")
    return RemoteState.Start(
      startId: entry.key.requestId, workspaceId: start.workspaceId, agent: start.agent,
      state: state, startedAt: start.startedAt, promptExcerpt: start.promptExcerpt,
      number: start.number, title: start.title, message: reply?.message,
      stateChangedAt: reply?.stateChangedAt)
  }

  func content(of startId: UUID) throws(ControlError) -> StartContent {
    guard let start = entry(of: startId)?.start else {
      throw ControlError(code: -32004, message: "start not found")
    }
    do {
      return StartContent(prompt: try prompts.read(startId), source: start.source)
    } catch {
      throw ControlError(
        code: -32000, message: "cannot read the prompt: \(error.localizedDescription)")
    }
  }

  @discardableResult
  func dismiss(_ startId: UUID) throws(ControlError) -> StartConversationReply? {
    guard let entry = entry(of: startId) else { return nil }
    guard !isRunning(entry.key) else {
      throw ControlError(code: -32000, message: "conversation still starting")
    }
    change(entry.key) { $0.start = nil }
    return entry.startReply
  }

  private func entry(of startId: UUID) -> Entry? {
    entries.first { $0.start != nil && $0.key.requestId == startId }
  }
}

extension RemoteRequestLog.Entry {
  var startReply: StartConversationReply? {
    guard verb == RemoteRequestLog.startVerb else { return nil }
    return try? JSONDecoder().decode(StartConversationReply.self, from: reply)
  }
}
