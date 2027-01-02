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
    case ongoing, ahead, unmatched, ended, read, superseded
  }

  func isOver(in macs: [Mac]) -> Bool {
    switch status(in: macs) {
    case .ongoing, .ahead: false
    case .unmatched, .ended, .read, .superseded: true
    }
  }

  func awaitsUpdate(in macs: [Mac]) -> Bool {
    guard let mac = macs[mac], mac.link == .connected, let contents = mac.contents else {
      return false
    }
    switch event {
    case .request(let id, _):
      return !mac.endedRequests.contains(id) && !contents.requests.contains { $0.id == id }
    case .waiting(let tab): return contents.tab(tab)?.activity?.state != .waiting
    case .done(let tab, let at?):
      if let activity = contents.tab(tab)?.activity { return activity.changedAt < at }
      if let startAt = clearedStartDate(for: tab, in: contents) { return startAt < at }
      return true
    case .done(_, nil), .jobWaiting, .other: return false
    }
  }

  func status(in macs: [Mac]) -> Status {
    guard let mac = macs[mac] else { return .ended }
    if case .request(let id, _) = event, mac.endedRequests.contains(id) { return .ended }
    guard mac.link == .connected, let contents = mac.contents else { return .ongoing }
    switch event {
    case .request(let id, _):
      return contents.requests.contains { $0.id == id } ? .ongoing : .unmatched
    case .waiting(let tab):
      return contents.tab(tab)?.activity?.state == .waiting ? .ongoing : .unmatched
    case .done(let tab, let at): return doneStatus(for: tab, at: at, in: contents)
    case .jobWaiting, .other: return .ongoing
    }
  }

  private func doneStatus(for tab: Mac.Tab.ID, at: Date?, in contents: Mac.Contents) -> Status {
    if let activity = contents.tab(tab)?.activity {
      if let at {
        if activity.changedAt < at { return .ahead }
        if activity.changedAt > at { return .superseded }
        if activity.state == .idle { return .read }
      }
      if case .done = activity.state { return .ongoing }
      return .unmatched
    }
    if let at, let startAt = clearedStartDate(for: tab, in: contents) {
      if startAt < at { return .ahead }
      if startAt > at { return .superseded }
      return .read
    }
    return .unmatched
  }

  private func clearedStartDate(for tabID: Mac.Tab.ID, in contents: Mac.Contents) -> Date? {
    guard let tab = contents.tab(tabID), tab.activity == nil,
      let start = contents.start(of: tab), [.failed, .notStarted].contains(start.state)
    else { return nil }
    return start.stateChangedAt
  }
}
