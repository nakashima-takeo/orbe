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

extension Mac {
  var answerOnMacText: String { "\(name) で回答してください" }
}

extension [Mac] {
  subscript(id: Mac.ID) -> Mac? { first { $0.id == id } }

  func label(for mac: Mac) -> String? { count > 1 ? mac.name : nil }

  func tab(waitingOn request: RequestRef) -> TabRef? {
    let owner = self[request.mac]?.contents?.requests.first { $0.id == request.id }?.owner
    guard case .tab(let id) = owner else { return nil }
    return TabRef(mac: request.mac, id: id)
  }

  func hasEnded(_ request: RequestRef) -> Bool {
    guard let mac = self[request.mac] else { return true }
    guard let contents = mac.contents else { return false }
    return !contents.requests.contains { $0.id == request.id }
  }
}

extension Mac.Contents {
  struct Origin {
    let workspace: String
    let title: String
    let tab: Mac.Tab.ID?
  }

  func tab(_ id: Mac.Tab.ID) -> Mac.Tab? { tabs.first { $0.id == id } }

  func workspaceName(_ id: Mac.Workspace.ID) -> String {
    workspaces.first { $0.id == id }?.name ?? ""
  }

  func origin(of request: Mac.Request) -> Origin? {
    switch request.owner {
    case .tab(let id):
      tab(id).map { Origin(workspace: workspaceName($0.workspaceID), title: $0.title, tab: id) }
    case .job(let workspaceID, let name):
      Origin(workspace: workspaceName(workspaceID), title: name, tab: nil)
    }
  }
}
