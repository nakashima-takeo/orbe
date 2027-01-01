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

  enum Status {
    case ongoing, ahead, ended, read, superseded
  }

  func isOver(in macs: [Mac]) -> Bool {
    switch status(in: macs) {
    case .ongoing, .ahead: false
    case .ended, .read, .superseded: true
    }
  }

  func awaitsUpdate(in macs: [Mac]) -> Bool {
    guard let mac = macs[mac], mac.link == .connected, let contents = mac.contents else {
      return false
    }
    switch event {
    case .request(let id, _):
      return !mac.answeredRequests.contains(id) && !contents.requests.contains { $0.id == id }
    case .waiting(let tab): return contents.tab(tab)?.activity?.state != .waiting
    case .done(let tab, let at?):
      guard let activity = contents.tab(tab)?.activity else { return true }
      return activity.changedAt < at
    case .done(_, nil), .jobWaiting, .other: return false
    }
  }

  func status(in macs: [Mac]) -> Status {
    guard let mac = macs[mac] else { return .ended }
    if case .request(let id, _) = event, mac.answeredRequests.contains(id) { return .superseded }
    guard mac.link == .connected, let contents = mac.contents else { return .ongoing }
    switch event {
    case .request(let id, _): return contents.requests.contains { $0.id == id } ? .ongoing : .ended
    case .waiting(let tab):
      return contents.tab(tab)?.activity?.state == .waiting ? .ongoing : .ended
    case .done(let tab, let at):
      guard let activity = contents.tab(tab)?.activity else { return .ended }
      if let at {
        if activity.changedAt < at { return .ahead }
        if activity.changedAt > at { return .superseded }
        if activity.state == .idle { return .read }
      }
      if case .done = activity.state { return .ongoing }
      return .ended
    case .jobWaiting, .other: return .ongoing
    }
  }
}
