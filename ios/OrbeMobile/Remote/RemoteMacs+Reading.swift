import Foundation
import Observation
import OrbeRemoteClient
import OrbeRemoteWire

struct Reading<Value: Equatable & Sendable> {
  let value: Loading<Value>
  let row: ReadRow
}

extension Reading where Value == Conversation {
  fileprivate var hasMessageWithoutState: Bool {
    guard case .tab(let tab) = row, tab.agentState == nil, case .loaded(let conversation) = value
    else { return false }
    return conversation.message != nil
  }
}

enum ReadRow: Equatable, Sendable {
  case tab(Tab)
  case request(RemoteRequest)
  case workspace(UUID)

  struct Tab: Equatable, Sendable {
    let kind: String
    let agentState: String?
    let stateChangedAt: RemoteTimestamp?
    let message: String?
    let isDormant: Bool
    let acceptsInstruction: Bool
  }

  fileprivate func isDone(at date: RemoteTimestamp) -> Bool {
    guard case .tab(let tab) = self else { return false }
    return tab.agentState == "done" && tab.stateChangedAt == date
  }
}

struct Readings {
  var conversations: [TabRef: Reading<Conversation>] = [:]
  var screens: [TabRef: Reading<String>] = [:]
  var contents: [RequestRef: Reading<RequestContent>] = [:]
  var options: [WorkspaceRef: Reading<[StartOption]>] = [:]

  func hasRead(_ ref: TabRef, as tab: Mac.Tab, at done: RemoteTimestamp) -> Bool {
    if let screen = screens[ref], screen.value != .failed, screen.row.isDone(at: done) {
      return true
    }
    guard let reading = conversations[ref], reading.row.isDone(at: done),
      case .loaded(let conversation) = reading.value
    else { return false }
    return !tab.showsScreen(insteadOf: conversation)
  }

  mutating func expect(_ prompt: String, in tab: TabRef) {
    guard let row = conversations[tab]?.row else { return }
    let conversation = Conversation(prompt: Excerpt(text: prompt), isAwaitingResponse: true)
    conversations[tab] = Reading(value: .loaded(conversation), row: row)
  }

  mutating func remove(_ mac: Mac.ID) {
    conversations = conversations.filter { $0.key.mac != mac }
    screens = screens.filter { $0.key.mac != mac }
    contents = contents.filter { $0.key.mac != mac }
    options = options.filter { $0.key.mac != mac }
  }

  mutating func forget(_ source: Source, unless row: ReadRow) {
    switch source {
    case .conversation(let tab):
      if let reading = conversations[tab], reading.row != row || reading.hasMessageWithoutState {
        conversations[tab] = nil
      }
    case .screen(let tab): if screens[tab]?.row != row { screens[tab] = nil }
    case .request(let request): if contents[request]?.row != row { contents[request] = nil }
    case .startOptions(let workspace):
      if options[workspace]?.row != row { options[workspace] = nil }
    }
  }
}

extension RemoteMacs {
  func conversation(of tab: TabRef) -> Loading<Conversation> {
    readings.conversations[tab]?.value ?? .loading
  }

  func screen(of tab: TabRef) -> Loading<String> { readings.screens[tab]?.value ?? .loading }

  func content(of request: RequestRef) -> Loading<RequestContent> {
    readings.contents[request]?.value ?? .loading
  }

  func startOptions(in workspace: WorkspaceRef) -> Loading<[StartOption]> {
    readings.options[workspace]?.value ?? .loading
  }

  func keepReading(_ source: Source) async {
    if let row = row(for: source) { readings.forget(source, unless: row) }
    var last: ReadRow?
    for await row in Observations({ [weak self] in self?.connectedRow(for: source) }) {
      if let row, row != last { last = await read(source) ? row : nil } else { last = row }
    }
  }

  @discardableResult func read(_ source: Source) async -> Bool {
    guard let row = connectedRow(for: source), let link = link(source.mac) else { return false }
    return switch source {
    case .conversation(let tab):
      await read(\.conversations, tab, row) { () throws(RequestFailure) in
        Conversation(
          try await link.conversation(of: tab.id), at: row, after: readings.conversations[tab])
      }
    case .screen(let tab):
      await read(\.screens, tab, row) { () throws(RequestFailure) in
        try await link.screenText(of: tab.id)
      }
    case .request(let request):
      await read(\.contents, request, row) { () throws(RequestFailure) in
        guard let content = RequestContent(try await link.content(of: request.id)) else {
          throw .unreadableReply
        }
        return content
      }
    case .startOptions(let workspace):
      await read(\.options, workspace, row) { () throws(RequestFailure) in
        try await link.startOptions(in: workspace.id).agents.map(StartOption.init)
      }
    }
  }

  private func read<Ref: Hashable, Value>(
    _ values: WritableKeyPath<Readings, [Ref: Reading<Value>]>, _ ref: Ref, _ row: ReadRow,
    _ work: () async throws(RequestFailure) -> Value
  ) async -> Bool {
    let value: Loading<Value>
    do throws(RequestFailure) {
      value = .loaded(try await retrying(while: { !Task.isCancelled }, work))
    } catch {
      switch error {
      case .unreachable, .cancelled: return false
      case .notFound, .unavailable, .refused, .unreadableReply: value = .failed
      }
    }
    readings[keyPath: values][ref] = Reading(value: value, row: row)
    return true
  }

  private func connectedRow(for source: Source) -> ReadRow? {
    link(source.mac)?.status == .connected ? row(for: source) : nil
  }

  private func row(for source: Source) -> ReadRow? {
    let state = link(source.mac)?.state
    return switch source {
    case .conversation(let tab), .screen(let tab): row(of: tab).map { .tab(ReadRow.Tab($0)) }
    case .request(let request):
      state?.requests.first { $0.requestId == request.id }.map(ReadRow.request)
    case .startOptions(let workspace):
      state?.workspaces.first { $0.id == workspace.id }.map { .workspace($0.id) }
    }
  }
}

extension Source {
  fileprivate var mac: Mac.ID {
    switch self {
    case .conversation(let tab), .screen(let tab): tab.mac
    case .request(let request): request.mac
    case .startOptions(let workspace): workspace.mac
    }
  }
}

extension Conversation {
  fileprivate init(
    _ conversation: RemoteConversation, at row: ReadRow, after last: Reading<Conversation>?
  ) {
    self.init(conversation)
    guard case .tab(let tab) = row else { return }
    let before: Conversation? = if case .loaded(let value) = last?.value { value } else { nil }
    if tab.agentState == nil, tab.kind == "harness", !tab.isDormant, !tab.acceptsInstruction,
      let message = before?.message, prompt == before?.prompt,
      case .tab(let previous) = last?.row,
      previous.agentState == "done" || previous.agentState == nil,
      response?.answersPrompt != true
    {
      isAwaitingResponse = false
      self.message = message
      return
    }
    let isFinished = tab.agentState == "done" || tab.agentState == "idle"
    isAwaitingResponse = !isFinished || (last?.row == row && before?.isAwaitingResponse == true)
    guard !isAwaitingResponse, response?.answersPrompt != true else { return }
    if tab.agentState == "done" {
      message = tab.message
    } else if case .tab(let read) = last?.row, read.stateChangedAt == tab.stateChangedAt {
      // 既読にすると、完了の文は Mac の一覧から消える。
      message = before?.message
    }
  }
}

extension ReadRow.Tab {
  fileprivate init(_ tab: RemoteState.Tab) {
    self.init(
      kind: tab.kind, agentState: tab.agentState, stateChangedAt: tab.stateChangedAt,
      message: tab.message, isDormant: tab.dormant,
      acceptsInstruction: tab.acceptsInstruction ?? false)
  }
}
