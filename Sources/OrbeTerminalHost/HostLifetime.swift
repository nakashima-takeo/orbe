import Foundation

public final class HostLifetime: @unchecked Sendable {
  enum SwapReadiness {
    case ready, otherConnections, ending
  }

  typealias Schedule =
    @Sendable (_ delay: DispatchTimeInterval, _ fire: @escaping @Sendable () -> Void) -> Void

  private enum Phase {
    case running, stopping, ended
  }

  private static let idleLimit = DispatchTimeInterval.seconds(10)
  private static let stopLimit = DispatchTimeInterval.seconds(5)
  // onStop と同じキューに置くと、onStop が詰まったときに、期限も来ない。
  private static let limitQueue = DispatchQueue(
    label: "dev.orbe.terminal-host.lifetime.limit", qos: .userInitiated)

  private let schedule: Schedule
  private let onStop: @Sendable () -> Void
  private let onEnd: @Sendable () -> Void
  private let queue = DispatchQueue(label: "dev.orbe.terminal-host.lifetime", qos: .userInitiated)
  private let lock = NSLock()
  private var phase = Phase.running
  private var terminals = 0
  private var connections = 0
  private var limit = 0

  public convenience init(
    onStop: @escaping @Sendable () -> Void, onEnd: @escaping @Sendable () -> Void
  ) {
    self.init(
      schedule: { Self.limitQueue.asyncAfter(deadline: .now() + $0, execute: $1) },
      onStop: onStop, onEnd: onEnd)
  }

  init(
    schedule: @escaping Schedule, onStop: @escaping @Sendable () -> Void,
    onEnd: @escaping @Sendable () -> Void
  ) {
    self.schedule = schedule
    self.onStop = onStop
    self.onEnd = onEnd
    lock.withLock { limitTime(to: Self.idleLimit) }
  }

  func admitConnection() -> Bool { admit(\.connections) }
  func admitTerminal() -> Bool { admit(\.terminals) }
  func connectionClosed() { release(\.connections) }
  func terminalEnded() { release(\.terminals) }

  public func quitRequested() {
    lock.withLock {
      if connections == 0 { beginStopping() }
    }
  }

  func stop() {
    lock.withLock { beginStopping() }
  }

  var isEnding: Bool { lock.withLock { phase != .running } }

  // 終わる途中で入れ替わると、ロックを持つのに、つなげない端末ホストが残る。
  var swapReadiness: SwapReadiness {
    lock.withLock {
      guard phase == .running else { return .ending }
      return connections == 1 ? .ready : .otherConnections
    }
  }

  private var isIdle: Bool { terminals == 0 && connections == 0 }

  private func admit(_ count: ReferenceWritableKeyPath<HostLifetime, Int>) -> Bool {
    lock.withLock {
      guard phase == .running else { return false }
      cancelLimit()
      self[keyPath: count] += 1
      return true
    }
  }

  private func release(_ count: ReferenceWritableKeyPath<HostLifetime, Int>) {
    lock.withLock {
      self[keyPath: count] -= 1
      switch phase {
      case .running: if isIdle { limitTime(to: Self.idleLimit) }
      case .stopping: if terminals == 0 { endAfterStopping() }
      case .ended: break
      }
    }
  }

  private func beginStopping() {
    guard phase == .running else { return }
    phase = .stopping
    queue.async(execute: onStop)
    limitTime(to: Self.stopLimit)
    if terminals == 0 { endAfterStopping() }
  }

  private func endAfterStopping() {
    queue.async { [self] in end() }
  }

  private func end() {
    let isFirst = lock.withLock {
      guard phase == .stopping else { return false }
      phase = .ended
      return true
    }
    if isFirst { onEnd() }
  }

  private func limitTime(to interval: DispatchTimeInterval) {
    cancelLimit()
    schedule(interval) { [weak self, limit] in self?.expire(limit) }
  }

  private func cancelLimit() {
    limit += 1
  }

  private func expire(_ limit: Int) {
    let isStopOverdue = lock.withLock {
      // 取り消した時限も、ロックを待っている間に取り消されたときは、ここまで来る。
      guard limit == self.limit else { return false }
      if phase == .stopping { return true }
      beginStopping()
      return false
    }
    if isStopOverdue { end() }
  }
}
