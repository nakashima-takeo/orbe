import Observation

extension AppState {
  func isShowing(_ target: PushTarget) -> Bool {
    target.subject.map { path.last == .detail($0) } ?? false
  }

  func open(_ target: PushTarget) {
    guard !isShowing(target) else { return }
    show(.agents)
    guard macs.all[target.mac]?.link == .connecting else { return showScreen(of: target) }
    path = []
    opening = Task {
      let links = Observations { self.macs.all[target.mac]?.link }
      for await link in links where link != .connecting {
        if !Task.isCancelled { showScreen(of: target) }
        return
      }
    }
  }

  private func showScreen(of target: PushTarget) {
    let all = macs.all
    guard let mac = all[target.mac], mac.link == .connected else {
      path = []
      return
    }
    let isOver = target.isOver(in: all)
    let subject = isOver ? target.tab.map(Subject.tab) : target.subject
    path = subject.map { [.detail($0)] } ?? []
    switch target.event {
    case .request where isOver: flash(Notice(text: Mac.Request.endedText))
    case .jobWaiting(let name): warn(mac.checkOnMacText, about: name)
    case .request, .waiting, .done, .other: break
    }
  }
}
