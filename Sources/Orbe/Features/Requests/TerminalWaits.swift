import Foundation

// 確認の始まりは、待ちの通知より遅れて届く。
final class TerminalWaits {
  private static let grace: TimeInterval = 2

  private struct Wait {
    let since: Date
    var isSettled: Bool
    let cancel: () -> Void
  }

  var onSettle: () -> Void = {}
  private let clock: TimerClock
  private var waits: [Int: Wait] = [:]

  init(clock: TimerClock) { self.clock = clock }

  func isSettled(_ tabId: Int) -> Bool { waits[tabId]?.isSettled == true }

  // since は、対応する確認の無い待ちが始まった時刻。
  func update(_ tabId: Int, since: Date?) {
    guard waits[tabId]?.since != since else { return }
    // 出ている待ちの間に、待ちの報告がもう一度届くことがある。
    if since != nil, isSettled(tabId) { return }
    waits.removeValue(forKey: tabId)?.cancel()
    guard let since else { return }
    let remaining = Self.grace - max(0, Date().timeIntervalSince(since))
    guard remaining > 0 else {
      waits[tabId] = Wait(since: since, isSettled: true, cancel: {})
      return
    }
    let cancel = clock.schedule(clock.now() + remaining, .main) { [weak self] in
      self?.waits[tabId]?.isSettled = true
      self?.onSettle()
    }
    waits[tabId] = Wait(since: since, isSettled: false, cancel: cancel)
  }
}
