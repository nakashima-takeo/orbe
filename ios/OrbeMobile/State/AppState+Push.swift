import Observation
import UserNotifications

extension AppState {
  func presentationOptions(for target: PushTarget) -> UNNotificationPresentationOptions {
    let all = macs.all
    guard all[target.mac] != nil else { return [] }
    switch target.status(in: all) {
    case .superseded, .read: return []
    case .ahead, .ended: return [.banner, .list, .sound]
    case .ongoing:
      return isShowingCompletion(of: target) ? [.list, .sound] : [.banner, .list, .sound]
    }
  }

  private func isShowingCompletion(of target: PushTarget) -> Bool {
    let all = macs.all
    guard case .done(let tabID, let at) = target.event,
      let mac = all[target.mac], mac.link == .connected,
      let subject = destination(of: target, in: all),
      isOpen(subject), let shown,
      isSame(shown.subject, subject),
      let displayedAt = shown.detail.completionAt
    else { return false }
    if let at { return displayedAt == at }
    return mac.contents?.tab(tabID)?.activity?.changedAt == displayedAt
  }

  func open(_ target: PushTarget) {
    let isOpen = isOpen(destination(of: target, in: macs.all))
    if isOpen { opening?.cancel() } else { show(.agents) }
    let link = macs.all[target.mac]?.link
    guard link != .connected else { return showScreen(of: target) }
    if !isOpen { path = [] }
    guard link == .connecting else { return }
    opening = Task {
      let links = Observations { self.macs.all[target.mac]?.link }
      for await link in links where link != .connecting {
        if !Task.isCancelled { showScreen(of: target) }
        return
      }
    }
  }

  func isOpen(_ subject: Subject?) -> Bool {
    guard case .detail(let opened) = path.last else { return false }
    return isSame(opened, subject)
  }

  private func isSame(_ opened: Subject, _ subject: Subject?) -> Bool {
    guard let subject else { return false }
    return opened == subject || macs.all.tab(shownBy: opened).map(Subject.tab) == subject
  }

  private func destination(of target: PushTarget, in all: [Mac]) -> Subject? {
    let subject = target.isOver(in: all) ? target.tab.map(Subject.tab) : target.subject
    guard case .tab(let tab) = subject else { return subject }
    if case .done = target.event, let start = all.clearedFailedStart(of: tab) {
      return .start(start)
    }
    return all.subject(of: tab)
  }

  private func showScreen(of target: PushTarget) {
    let all = macs.all
    guard let mac = all[target.mac], mac.link == .connected else { return }
    let isOver = target.isOver(in: all)
    let subject = destination(of: target, in: all)
    if !isOpen(subject) {
      path = []
      if let subject { open(.detail(subject)) }
    } else if case .request(let request, _, _) = shown?.detail.body, hasEndedOnMac(request) {
      shown = nil
    }
    switch target.event {
    case .request where isOver: flash(Notice(text: Mac.Request.endedText))
    case .jobWaiting(let name): warn(mac.checkOnMacText, about: name)
    case .request, .waiting, .done, .other: break
    }
  }
}
