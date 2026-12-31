import Foundation
import Observation
import OrbeRemoteClient
import OrbeRemoteWire

struct Reading<Value: Equatable & Sendable> {
  let value: Loading<Value>
  let row: ReadRow
}

enum ReadRow: Equatable, Sendable {
  case tab(Tab)
  case request(RemoteRequest)
  case workspace(UUID)

  struct Tab: Equatable, Sendable {
    let agentState: String?
    let stateChangedAt: RemoteTimestamp?
    let message: String?
    let isDormant: Bool
  }
}

struct Readings {
  var conversations: [TabRef: Reading<Conversation>] = [:]
  var screens: [TabRef: Reading<String>] = [:]
  var contents: [RequestRef: Reading<RequestContent>] = [:]
  var options: [WorkspaceRef: Reading<[StartOption]>] = [:]

  func done(in tab: TabRef) -> RemoteTimestamp? {
    let rows = [
      conversations[tab].flatMap { $0.value == .failed ? nil : $0.row },
      screens[tab].flatMap { $0.value == .failed ? nil : $0.row },
    ]
    for case .tab(let row)? in rows where row.agentState == "done" { return row.stateChangedAt }
    return nil
  }

  mutating func expect(_ prompt: String, in tab: TabRef) {
    guard let row = conversations[tab]?.row else { return }
    let conversation = Conversation(prompt: Excerpt(text: prompt))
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
    case .conversation(let tab): if conversations[tab]?.row != row { conversations[tab] = nil }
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
        Conversation(try await link.conversation(of: tab.id))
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

extension ReadRow.Tab {
  fileprivate init(_ tab: RemoteState.Tab) {
    self.init(
      agentState: tab.agentState, stateChangedAt: tab.stateChangedAt, message: tab.message,
      isDormant: tab.dormant)
  }
}
