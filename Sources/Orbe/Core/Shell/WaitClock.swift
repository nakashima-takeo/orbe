import Foundation

struct WaitClock: Sendable {
  struct Instant: Comparable, Sendable {
    fileprivate let seconds: TimeInterval

    static func + (instant: Instant, interval: TimeInterval) -> Instant {
      Instant(seconds: instant.seconds + interval)
    }

    static func - (later: Instant, earlier: Instant) -> TimeInterval {
      later.seconds - earlier.seconds
    }

    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.seconds < rhs.seconds }
  }

  var now: @Sendable () -> Instant
  var sleep:
    @Sendable (
      _ deadline: Instant?, _ park: (TimeInterval?) -> Bool,
      _ unpark: @escaping @Sendable () -> Void
    ) -> Bool
}

extension WaitClock {
  @discardableResult
  func sleep(on semaphore: DispatchSemaphore, until deadline: Instant?) -> Bool {
    sleep(
      deadline,
      { seconds in
        guard let seconds else {
          semaphore.wait()
          return true
        }
        return semaphore.wait(timeout: .now() + seconds) == .success
      },
      { semaphore.signal() })
  }

  @discardableResult
  func sleep(on condition: NSCondition, until deadline: Instant?) -> Bool {
    sleep(
      deadline,
      { seconds in
        guard let seconds else {
          condition.wait()
          return true
        }
        return condition.wait(until: Date().addingTimeInterval(seconds))
      },
      {
        condition.lock()
        condition.broadcast()
        condition.unlock()
      })
  }

  static let wall: WaitClock = {
    let now: @Sendable () -> Instant = { Instant(seconds: Date().timeIntervalSinceReferenceDate) }
    return WaitClock(
      now: now, sleep: { deadline, park, _ in park(deadline.map { max(0, $0 - now()) }) })
  }()
}
