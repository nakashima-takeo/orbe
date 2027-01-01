import Foundation
import OrbeRemoteClient
import OrbeRemoteWire

extension Mac {
  @MainActor init(_ link: any RemoteLink, hiding answered: Set<RequestRef>) {
    let mac = link.mac
    self.init(
      id: mac.id, name: mac.name, link: Link(link), contents: link.state.map(Contents.init),
      clockOffset: link.clockOffset, snapshotGeneration: link.snapshotGeneration,
      answeredRequests: Set(answered.lazy.filter { $0.mac == mac.id }.map(\.id)))
    contents?.requests.removeAll { answeredRequests.contains($0.id) }
  }
}

extension Mac.Link {
  @MainActor fileprivate init(_ link: any RemoteLink) {
    self =
      switch link.status {
      case .connected where link.state != nil: .connected
      case .connecting, .connected: .connecting
      case .unreachable(let reason):
        .unreachable(Mac.Obstacle(reason), lastConnected: link.mac.lastConnectedAt)
      }
  }
}

extension Mac.Obstacle {
  init(_ reason: UnreachableReason) {
    self =
      switch reason {
      case .noTailnet: .tailscaleOff
      case .noResponse: .noAnswer
      case .notRegistered: .notRegistered
      case .orbeOutdated: .outdatedOrbe
      }
  }
}

extension Mac.Contents {
  init(_ state: RemoteState) {
    self.init(
      workspaces: state.workspaces.sorted { $0.order < $1.order }.map {
        Mac.Workspace(
          id: $0.id, name: $0.name,
          path: $0.rootPath.replacing(#/^/Users/(?!Shared/)[^/]+/#, with: "~", maxReplacements: 1))
      },
      tabs: state.tabs.sorted { $0.order < $1.order }.map(Mac.Tab.init),
      requests: state.requests.compactMap(Mac.Request.init))
  }
}

extension Mac.Tab {
  init(_ tab: RemoteState.Tab) {
    self.init(
      id: tab.tabId, workspaceID: tab.workspaceId, title: tab.title,
      kind: tab.kind == "terminal" ? .terminal : .harness,
      agent: tab.kind != "terminal" || tab.agentState != nil || tab.dormant ? tab.agent : nil,
      activity: Mac.Activity(tab), isDormant: tab.dormant, isHeldByJob: tab.heldByJob,
      acceptsInstruction: tab.acceptsInstruction ?? false)
  }
}

extension Mac.Activity {
  fileprivate init?(_ tab: RemoteState.Tab) {
    guard let changedAt = tab.stateChangedAt else { return nil }
    let state: Mac.AgentState
    switch tab.agentState {
    case "waiting": state = .waiting
    case "done": state = .done(message: tab.message)
    case "working": state = .working
    case "idle": state = .idle
    default: return nil
    }
    self.init(state: state, changedAt: changedAt.date)
  }
}

extension Mac.Request {
  init?(_ request: RemoteRequest) {
    let owner: Owner
    switch (request.job, request.tabId, request.background) {
    case (let job?, _, _): owner = .job(workspaceID: job.workspaceId, name: job.name)
    case (nil, let tab?, let background?): owner = .background(tab: tab, folder: background.cwd)
    case (nil, let tab?, nil): owner = .tab(tab)
    case (nil, nil, _): return nil
    }
    let kind =
      switch request.kind {
      case "question": "質問"
      case "permission": "許可"
      case "plan": "計画"
      default: String?.none
      }
    self.init(
      id: request.requestId, owner: owner, agent: request.agent,
      heading: request.heading ?? kind ?? "確認", raisedAt: request.raisedAt.date,
      isAnswerable: request.answerable && kind != nil)
  }
}
