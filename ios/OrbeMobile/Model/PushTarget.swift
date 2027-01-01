import Foundation

struct PushTarget: Equatable, Sendable {
  enum Event: Equatable, Sendable {
    case request(Mac.Request.ID, tab: Mac.Tab.ID?)
    case waiting(Mac.Tab.ID)
    case done(Mac.Tab.ID, at: Date? = nil)
    case jobWaiting(name: String?)
    case other(tab: Mac.Tab.ID?)
  }

  let mac: Mac.ID
  let event: Event
}

extension PushTarget {
  var subject: Subject? {
    if case .request(let id, _) = event {
      .request(RequestRef(mac: mac, id: id))
    } else {
      tab.map(Subject.tab)
    }
  }

  var tab: TabRef? {
    let id: Mac.Tab.ID? =
      switch event {
      case .request(_, let tab), .other(let tab): tab
      case .waiting(let tab), .done(let tab, _): tab
      case .jobWaiting: nil
      }
    return id.map { TabRef(mac: mac, id: $0) }
  }

  func isOver(in macs: [Mac]) -> Bool { status(in: macs) != .keep }

  func isSupersededDone(in macs: [Mac]) -> Bool { status(in: macs) == .supersededDone }

  private enum Status {
    case keep, ended, supersededDone
  }

  private func status(in macs: [Mac]) -> Status {
    guard let mac = macs[mac] else { return .ended }
    guard mac.link == .connected, let contents = mac.contents else { return .keep }
    switch event {
    case .request(let id, _): return contents.requests.contains { $0.id == id } ? .keep : .ended
    case .waiting(let tab): return contents.tab(tab)?.activity?.state == .waiting ? .keep : .ended
    case .done(let tab, let at):
      guard let activity = contents.tab(tab)?.activity, case .done = activity.state else {
        return .ended
      }
      if let at, activity.changedAt > at { return .supersededDone }
      return .keep
    case .jobWaiting, .other: return .keep
    }
  }
}
