import OrbeRemoteWire

extension PushTarget {
  init(_ push: PushSubject, with keys: PushKeys, forOpening: Bool = false) {
    let event: Event =
      switch (push.requestId, PushSubject.Kind(rawValue: push.kind), push.tabId) {
      case (let request?, _, let tab): .request(request, tab: tab)
      case (nil, .waiting, let tab?): .waiting(tab)
      case (nil, .done, let tab?) where forOpening: .done(tab)
      case (nil, .done, let tab?):
        .done(tab, at: push.openDetails(with: keys)?.stateChangedAt?.date)
      case (nil, .jobWaiting, _): .jobWaiting(name: push.openDetails(with: keys)?.job?.name)
      case (nil, _, let tab): .other(tab: tab)
      }
    self.init(mac: push.macId, event: event)
  }
}
