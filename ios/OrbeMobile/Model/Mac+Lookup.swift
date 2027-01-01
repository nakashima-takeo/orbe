import Foundation

enum Subject: Hashable, Sendable {
  case tab(TabRef)
  case request(RequestRef)

  var mac: Mac.ID {
    switch self {
    case .tab(let ref): ref.mac
    case .request(let ref): ref.mac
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

extension Mac.Request {
  static let endedText = "この問い合わせは終了しています"
}

extension Mac.Tab {
  var isShell: Bool { kind == .terminal && agent == nil }

  var hasScreen: Bool { kind == .terminal && !isDormant }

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

  func hasClosed(_ tab: TabRef) -> Bool { isGone(tab.mac) { $0.tab(tab.id) != nil } }

  func hasRemoved(_ workspace: WorkspaceRef) -> Bool {
    isGone(workspace.mac) { contents in contents.workspaces.contains { $0.id == workspace.id } }
  }

  private func isGone(_ mac: Mac.ID, isPresent: (Mac.Contents) -> Bool) -> Bool {
    guard let mac = self[mac] else { return true }
    return mac.contents.map { !isPresent($0) } ?? false
  }
}

extension Mac.Contents {
  struct Origin {
    let workspace: String
    let title: String
  }

  func tab(_ id: Mac.Tab.ID) -> Mac.Tab? { tabs.first { $0.id == id } }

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
