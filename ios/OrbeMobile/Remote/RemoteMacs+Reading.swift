import Foundation
import Observation
import OrbeRemoteClient
import OrbeRemoteWire

struct Reading<Value: Equatable & Sendable> {
  let value: Loading<Value>
  let row: ReadRow
}

extension Reading where Value == Conversation {
  var conversation: Conversation? { if case .loaded(let value) = value { value } else { nil } }

  fileprivate var hasMessageWithoutState: Bool {
    guard case .tab(let tab) = row, tab.agentState == nil else { return false }
    return conversation?.message != nil
  }
}

enum ReadRow: Equatable, Sendable {
  case tab(Tab)
  case request(RemoteRequest)
  case start(UUID)
  case workspace(UUID)

  struct Tab: Equatable, Sendable {
    let agentState: String?
    let stateChangedAt: RemoteTimestamp?
    let message: String?
    let isDormant: Bool
    let holdsClearedMessage: Bool
    let startState: String?
    var queued: [UUID]
  }

  fileprivate func isSameState(as other: ReadRow?) -> Bool {
    guard case .tab(var tab) = self, case .tab(let before) = other else { return false }
    tab.queued = before.queued
    return tab == before
  }

  fileprivate var doneAt: Date? {
    guard case .tab(let tab) = self, tab.agentState == "done" else { return nil }
    return tab.stateChangedAt?.date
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
  var starts: [StartRef: Reading<Mac.Start.Content>] = [:]
  var options: [WorkspaceRef: Reading<[StartOption]>] = [:]
  var sources: [WorkspaceRef: Reading<WorktreeSources>] = [:]
  var latestSources: [WorkspaceRef: Reading<WorktreeSources>] = [:]

  func completionDate(of source: Source) -> Date? {
    switch source {
    case .conversation(let tab):
      guard let reading = conversations[tab], case .loaded = reading.value else { return nil }
      return reading.row.doneAt
    case .screen(let tab):
      guard let reading = screens[tab], case .loaded = reading.value else { return nil }
      return reading.row.doneAt
    case .request, .start, .startOptions, .worktreeSources, .latestWorktreeSources:
      return nil
    }
  }

  func hasRead(_ ref: TabRef, as tab: Mac.Tab, at done: RemoteTimestamp) -> Bool {
    if let screen = screens[ref], screen.value != .failed, screen.row.isDone(at: done) {
      return true
    }
    guard let reading = conversations[ref], reading.row.isDone(at: done),
      case .loaded(let conversation) = reading.value
    else { return false }
    return !tab.showsScreen(insteadOf: conversation)
  }

  // 送信の結果が届く前に、指示が載った会話や、応答まで終わった会話を読み終えていることがある。
  mutating func expect(_ prompt: String, in tab: TabRef, after before: Conversation?) {
    guard let last = conversations[tab] else { return }
    var read = last.conversation ?? before ?? Conversation()
    let followed = read.followed(by: prompt)
    if before.map(read.hasSameExchange) ?? (read.prompt != followed.prompt) {
      read = followed
    } else if read.isInProgress, read.response?.answersPrompt != true,
      read.prompt == followed.prompt
    {
      read.isPromptSentHere = true
    }
    conversations[tab] = Reading(value: .loaded(read), row: last.row)
  }

  mutating func remove(_ mac: Mac.ID) {
    conversations = conversations.filter { $0.key.mac != mac }
    screens = screens.filter { $0.key.mac != mac }
    contents = contents.filter { $0.key.mac != mac }
    starts = starts.filter { $0.key.mac != mac }
    options = options.filter { $0.key.mac != mac }
    sources = sources.filter { $0.key.mac != mac }
    latestSources = latestSources.filter { $0.key.mac != mac }
  }

  mutating func forget(_ source: Source, unless row: ReadRow) {
    switch source {
    case .conversation(let tab):
      if let reading = conversations[tab], reading.row != row || reading.hasMessageWithoutState {
        conversations[tab] = nil
      }
    case .screen(let tab): if screens[tab]?.row != row { screens[tab] = nil }
    case .request(let request): if contents[request]?.row != row { contents[request] = nil }
    case .start(let start): if starts[start]?.row != row { starts[start] = nil }
    case .startOptions(let workspace):
      if options[workspace]?.row != row { options[workspace] = nil }
    case .worktreeSources(let workspace):
      if sources[workspace]?.row != row { sources[workspace] = nil }
    case .latestWorktreeSources(let workspace):
      if latestSources[workspace]?.row != row { latestSources[workspace] = nil }
    }
  }
}

extension RemoteMacs {
  func conversation(of tab: TabRef) -> Loading<Conversation> {
    readings.conversations[tab]?.value ?? .loading
  }

  func screen(of tab: TabRef) -> Loading<String> { readings.screens[tab]?.value ?? .loading }

  func completionDate(of source: Source) -> Date? { readings.completionDate(of: source) }

  func content(of request: RequestRef) -> Loading<RequestContent> {
    readings.contents[request]?.value ?? .loading
  }

  func content(of start: StartRef) -> Loading<Mac.Start.Content> {
    readings.starts[start]?.value ?? .loading
  }

  func startOptions(in workspace: WorkspaceRef) -> Loading<[StartOption]> {
    readings.options[workspace]?.value ?? .loading
  }

  func worktreeSources(in workspace: WorkspaceRef) -> Loading<WorktreeSources> {
    readings.sources[workspace]?.value ?? .loading
  }

  func latestWorktreeSources(in workspace: WorkspaceRef) -> Loading<WorktreeSources> {
    readings.latestSources[workspace]?.value ?? .loading
  }

  func keepReading(_ source: Source) async {
    defer {
      if case .latestWorktreeSources(let workspace) = source {
        readings.latestSources[workspace] = nil
      }
    }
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
    case .start(let start):
      await read(\.starts, start, row) { () throws(RequestFailure) in
        let content = try await link.startContent(of: start.id)
        return Mac.Start.Content(prompt: content.prompt, source: content.source)
      }
    case .startOptions(let workspace):
      await read(\.options, workspace, row) { () throws(RequestFailure) in
        try await link.startOptions(in: workspace.id).agents.map(StartOption.init)
      }
    case .worktreeSources(let workspace):
      await read(\.sources, workspace, row) { () throws(RequestFailure) in
        WorktreeSources(try await link.startSources(in: workspace.id, refresh: false))
      }
    case .latestWorktreeSources(let workspace):
      await read(\.latestSources, workspace, row) { () throws(RequestFailure) in
        WorktreeSources(try await link.startSources(in: workspace.id, refresh: true))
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
    case .conversation(let tab), .screen(let tab):
      row(of: tab).map { row in
        let start = state?.starts.first { $0.startId == row.startId }
        return .tab(ReadRow.Tab(row, startState: start?.state))
      }
    case .request(let request):
      state?.requests.first { $0.requestId == request.id }.map(ReadRow.request)
    case .start(let start):
      state?.starts.first { $0.startId == start.id && $0.state != "starting" }
        .map { .start($0.startId) }
    case .startOptions(let workspace):
      state?.workspaces.first { $0.id == workspace.id }.map { .workspace($0.id) }
    case .worktreeSources(let workspace), .latestWorktreeSources(let workspace):
      link(source.mac)?.canStartFromSources == true ? row(for: .startOptions(workspace)) : nil
    }
  }
}

extension Source {
  fileprivate var mac: Mac.ID {
    switch self {
    case .conversation(let tab), .screen(let tab): tab.mac
    case .request(let request): request.mac
    case .start(let start): start.mac
    case .startOptions(let workspace), .worktreeSources(let workspace),
      .latestWorktreeSources(let workspace):
      workspace.mac
    }
  }
}

extension Conversation {
  fileprivate init(
    _ conversation: RemoteConversation, at row: ReadRow, after last: Reading<Conversation>?
  ) {
    self.init(conversation)
    guard case .tab(let tab) = row else { return }
    let before = last?.conversation
    if tab.holdsClearedMessage, let message = before?.message, prompt == before?.prompt,
      case .tab(let previous) = last?.row,
      previous.agentState == "done" || previous.agentState == nil,
      response?.answersPrompt != true
    {
      isAwaitingResponse = false
      self.message = message
      return
    }
    let isFinished = tab.agentState == "done" || tab.agentState == "idle"
    let isSameExchange = before.map(hasSameExchange) == true
    let isUnchanged = isSameExchange && row.isSameState(as: last?.row)
    isAwaitingResponse = !isFinished || (isUnchanged && before?.isAwaitingResponse == true)
    isInProgress =
      tab.agentState == "working" || tab.agentState == "waiting"
      || (isUnchanged && before?.isInProgress == true)
    isPromptSentHere = isInProgress && isSameExchange && before?.isPromptSentHere == true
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
  fileprivate init(_ tab: RemoteState.Tab, startState: String?) {
    self.init(
      agentState: tab.agentState, stateChangedAt: tab.stateChangedAt, message: tab.message,
      isDormant: tab.dormant,
      holdsClearedMessage: tab.agentState == nil && Mac.Tab(tab).isUnconnectedHarness,
      startState: startState, queued: (tab.queuedInstructions ?? []).map(\.id))
  }
}
