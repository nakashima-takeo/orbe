import Foundation

enum Subject: Hashable, Sendable {
  case tab(TabRef)
  case request(RequestRef)
  case start(StartRef)

  var mac: Mac.ID {
    switch self {
    case .tab(let ref): ref.mac
    case .request(let ref): ref.mac
    case .start(let ref): ref.mac
    }
  }
}

struct Outage: Equatable, Sendable {
  let mac: String
  let obstacle: Mac.Obstacle
  let lastConnected: Date?
}

extension Mac {
  var answerOnMacText: String { "\(name) で回答してください" }

  var checkOnMacText: String { "\(name) で確認してください。" }

  var notStartedText: String { "まだ動き出していません。\(name) で確認してください。" }

  var notStartedNote: String {
    "前の指示は、まだ動き出していません。後から動き出すことがあるため、\(name) で確認してから送信してください。"
  }

  var outage: Outage? {
    guard case .unreachable(let obstacle, let date) = link else { return nil }
    return Outage(mac: name, obstacle: obstacle, lastConnected: date)
  }

  var listedContents: Contents? { outage == nil ? contents : nil }

  func localTime(_ date: Date) -> Date { date.addingTimeInterval(-clockOffset) }
}

extension Mac.Start {
  var title: String {
    let mark = number.map { "#\($0) " } ?? ""
    return mark + (name ?? excerpt ?? "新しい会話")
  }
}

extension Mac.Request {
  static let endedText = "この問い合わせは終了しています"
}

extension Mac.Tab {
  var isShell: Bool { kind == .terminal && agent == nil }

  var isInProgress: Bool {
    switch activity?.state {
    case .working, .waiting: true
    case .done, .idle, nil: false
    }
  }

  var hasScreen: Bool { kind == .terminal && !isDormant }

  var isUnconnectedHarness: Bool {
    kind == .harness && !isDormant && !acceptsInstruction && !isHeldByJob
  }

  func showsScreen(insteadOf conversation: Conversation) -> Bool {
    guard hasScreen, conversation.response == nil else { return false }
    guard conversation.prompt != nil else { return true }
    switch activity?.state {
    case .done, .idle: return conversation.message == nil && !conversation.isAwaitingResponse
    case .waiting, .working, nil: return false
    }
  }
}

extension [Mac] {
  subscript(id: Mac.ID) -> Mac? { first { $0.id == id } }

  func label(for mac: Mac) -> String? { count > 1 ? mac.name : nil }

  func tab(_ ref: TabRef) -> Mac.Tab? { self[ref.mac]?.contents?.tab(ref.id) }

  func canQueue(in ref: TabRef) -> Bool {
    guard self[ref.mac]?.offersQueue == true, let tab = tab(ref) else { return false }
    return tab.isInProgress && !tab.isHeldByJob
  }

  func lists(_ ref: QueuedRef) -> Bool {
    tab(ref.tab)?.queued.contains { $0.id == ref.id } == true
  }

  func start(_ ref: StartRef) -> Mac.Start? {
    self[ref.mac]?.contents?.starts.first { $0.id == ref.id }
  }

  func conversation(startedAs ref: StartRef) -> Mac.StartedConversation? {
    self[ref.mac]?.contents?.conversation(startedAs: ref.id)
  }

  func tab(shownBy subject: Subject) -> TabRef? {
    switch subject {
    case .tab(let ref): return ref
    case .request: return nil
    case .start(let ref):
      guard case .tab(let tab) = conversation(startedAs: ref) else { return nil }
      return TabRef(mac: ref.mac, id: tab.id)
    }
  }

  func subject(of ref: TabRef) -> Subject {
    guard let contents = self[ref.mac]?.contents, let tab = contents.tab(ref.id) else {
      return .tab(ref)
    }
    return contents.subject(of: tab, on: ref.mac)
  }

  func clearedFailedStart(of ref: TabRef) -> StartRef? {
    guard let contents = self[ref.mac]?.contents, let tab = contents.tab(ref.id),
      let start = contents.clearedFailedStart(of: tab)
    else { return nil }
    return StartRef(mac: ref.mac, id: start.id)
  }

  func workspace(_ ref: WorkspaceRef) -> Mac.Workspace? {
    self[ref.mac]?.contents?.workspaces.first { $0.id == ref.id }
  }

  func tab(waitingOn request: RequestRef) -> TabRef? {
    let owner = self[request.mac]?.contents?.requests.first { $0.id == request.id }?.owner
    guard case .tab(let id) = owner else { return nil }
    return TabRef(mac: request.mac, id: id)
  }

  func hasEnded(_ request: RequestRef) -> Bool {
    isGone(request.mac) { contents in contents.requests.contains { $0.id == request.id } }
  }

  func hasEnded(_ start: StartRef) -> Bool {
    isGone(start.mac) { contents in contents.starts.contains { $0.id == start.id } }
  }

  func hasClosed(_ tab: TabRef) -> Bool { isGone(tab.mac) { $0.tab(tab.id) != nil } }

  func hasRemoved(_ workspace: WorkspaceRef) -> Bool {
    isGone(workspace.mac) { contents in contents.workspaces.contains { $0.id == workspace.id } }
  }

  private func isGone(_ mac: Mac.ID, isPresent: (Mac.Contents) -> Bool) -> Bool {
    guard let mac = self[mac] else { return true }
    return mac.contents.map { !isPresent($0) } ?? false
  }
}

extension Mac {
  enum StartedConversation: Equatable {
    case pending(Start)
    case tab(Tab)
  }
}

extension Mac.Contents {
  struct Origin {
    let workspace: String
    let title: String
  }

  func tab(_ id: Mac.Tab.ID) -> Mac.Tab? { tabs.first { $0.id == id } }

  func conversation(startedAs id: Mac.Start.ID) -> Mac.StartedConversation? {
    let start = starts.first { $0.id == id }
    if start?.state != .failed, let tab = tabs.first(where: { $0.startID == id }) {
      return .tab(tab)
    }
    return start.map(Mac.StartedConversation.pending)
  }

  func start(of tab: Mac.Tab) -> Mac.Start? {
    tab.startID.flatMap { id in starts.first { $0.id == id } }
  }

  func failedStart(of tab: Mac.Tab) -> Mac.Start? {
    guard let start = start(of: tab), start.state == .failed,
      let failedAt = start.stateChangedAt,
      tab.isUnconnectedHarness,
      case .done = tab.activity?.state, tab.activity?.changedAt == failedAt
    else { return nil }
    return start
  }

  func clearedFailedStart(of tab: Mac.Tab) -> Mac.Start? {
    guard let start = start(of: tab), start.state == .failed,
      start.stateChangedAt != nil,
      tab.isUnconnectedHarness, tab.activity == nil
    else { return nil }
    return start
  }

  func tab(failedAs id: Mac.Start.ID, at date: Date) -> Mac.Tab? {
    tabs.first { tab in
      tab.startID == id && failedStart(of: tab)?.id == id && tab.activity?.changedAt == date
    }
  }

  func subject(of tab: Mac.Tab, on mac: Mac.ID) -> Subject {
    if let start = failedStart(of: tab) {
      return .start(StartRef(mac: mac, id: start.id))
    }
    if let start = start(of: tab), start.state == .starting {
      return .start(StartRef(mac: mac, id: start.id))
    }
    return .tab(TabRef(mac: mac, id: tab.id))
  }

  // 始まったことが分かる前に Orbe を開き直すと、動き出した後も Mac の記録が残る。
  func stalledStart(of tab: Mac.Tab) -> Mac.Start? {
    guard let start = start(of: tab), [.notStarted, .unknown].contains(start.state) else {
      return nil
    }
    if let failedAt = start.stateChangedAt {
      guard tab.isUnconnectedHarness else { return nil }
      return switch tab.activity?.state {
      case .done where tab.activity?.changedAt == failedAt: start
      case nil: start
      case .done, .waiting, .working, .idle: nil
      }
    }
    if tab.kind == .harness {
      guard !tab.isHeldByJob, tab.activity == nil else { return nil }
      return start
    }
    return switch tab.activity?.state {
    case .waiting, .working, .done: nil
    case .idle, nil: start
    }
  }

  // エージェントの最初の報告が届くまで、タブの題とエージェントからは、どの会話かが分からない。
  func heading(of tab: Mac.Tab) -> (title: String, agent: String?) {
    guard tab.activity == nil, let start = start(of: tab) else { return (tab.title, tab.agent) }
    return (start.title, tab.agent ?? start.agent)
  }

  func workspaceName(_ id: Mac.Workspace.ID) -> String {
    workspaces.first { $0.id == id }?.name ?? ""
  }

  func origin(of request: Mac.Request) -> Origin? {
    switch request.owner {
    case .tab(let id), .background(let id, _):
      tab(id).map { Origin(workspace: workspaceName($0.workspaceID), title: $0.title) }
    case .job(let workspaceID, let name):
      Origin(workspace: workspaceName(workspaceID), title: name)
    }
  }
}
