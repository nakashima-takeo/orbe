import Foundation

struct AgentList: Equatable {
  struct Row: Identifiable, Equatable {
    let subject: Subject
    let id: String
    let workspace: String
    let title: String
    let agent: String
    let mac: String?
    let since: Date
    let message: String?
    var isJob = false
  }

  private(set) var waiting: [Row] = []
  private(set) var done: [Row] = []
  private(set) var working: [Row] = []

  init(_ macs: [Mac]) {
    for mac in macs {
      guard let contents = mac.contents else { continue }
      let label = macs.label(for: mac)
      waiting += contents.requests.compactMap { Row($0, on: mac, contents, label: label) }
      for tab in contents.tabs {
        guard let activity = tab.activity else { continue }
        switch activity.state {
        case .done(let message):
          done.append(Row(tab, activity, on: mac, contents, label: label, message: message))
        case .working:
          working.append(Row(tab, activity, on: mac, contents, label: label, message: nil))
        case .waiting, .idle: break
        }
      }
    }
    waiting.sort { $0.since < $1.since }
    done.sort { $0.since > $1.since }
    working.sort { $0.since > $1.since }
  }
}

extension AgentList.Row {
  fileprivate init?(
    _ request: Mac.Request, on mac: Mac, _ contents: Mac.Contents, label: String?
  ) {
    guard let origin = contents.origin(of: request) else { return nil }
    self.init(
      subject: origin.tab.map { .tab(TabRef(mac: mac.id, id: $0)) }
        ?? .job(RequestRef(mac: mac.id, id: request.id)),
      id: "\(mac.id)/\(request.id)", workspace: origin.workspace, title: origin.title,
      agent: request.agent, mac: label, since: request.raisedAt,
      message: request.isAnswerable ? request.heading : mac.answerOnMacText,
      isJob: origin.tab == nil)
  }

  fileprivate init(
    _ tab: Mac.Tab, _ activity: Mac.Activity, on mac: Mac, _ contents: Mac.Contents,
    label: String?, message: String?
  ) {
    self.init(
      subject: .tab(TabRef(mac: mac.id, id: tab.id)), id: "\(mac.id)/\(tab.id)",
      workspace: contents.workspaceName(tab.workspaceID), title: tab.title,
      agent: activity.agent, mac: label, since: activity.changedAt, message: message)
  }
}
