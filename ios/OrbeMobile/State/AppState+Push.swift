import Observation

extension AppState {
  func isShowingCompletion(of target: PushTarget) -> Bool {
    guard case .done = target.event, isOpen(target), let shown else { return false }
    return macs.all[target.mac]?.link == .connected && shown.showsCompletion
  }

  func open(_ target: PushTarget) {
    if isOpen(target) {
      opening?.cancel()
    } else {
      show(.agents)
      path = []
    }
    guard macs.all[target.mac]?.link == .connecting else { return showScreen(of: target) }
    opening = Task {
      let links = Observations { self.macs.all[target.mac]?.link }
      for await link in links where link != .connecting {
        if !Task.isCancelled { showScreen(of: target) }
        return
      }
    }
  }

  private func isOpen(_ target: PushTarget) -> Bool {
    target.subject.map { path.last == .detail($0) } ?? false
  }

  private func showScreen(of target: PushTarget) {
    let all = macs.all
    guard let mac = all[target.mac], mac.link == .connected else { return }
    let isOver = target.isOver(in: all)
    let subject = isOver ? target.tab.map(Subject.tab) : target.subject
    path = subject.map { [.detail($0)] } ?? []
    if case .request(let request, _, _) = shown?.body, hasEndedOnMac(request) { shown = nil }
    switch target.event {
    case .request where isOver: flash(Notice(text: Mac.Request.endedText))
    case .jobWaiting(let name): warn(mac.checkOnMacText, about: name)
    case .request, .waiting, .done, .other: break
    }
  }
}
