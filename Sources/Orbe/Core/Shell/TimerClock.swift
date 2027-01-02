import Foundation

struct TimerClock: Sendable {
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
  var schedule:
    @Sendable (_ deadline: Instant, _ queue: DispatchQueue, _ fire: @escaping () -> Void) ->
      @Sendable () -> Void
}

extension TimerClock {
  static let uptime: TimerClock = {
    let now: @Sendable () -> Instant = {
      Instant(seconds: TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000)
    }
    return TimerClock(
      now: now,
      schedule: { deadline, queue, fire in
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler {
          timer.cancel()
          fire()
        }
        timer.schedule(deadline: .now() + max(0, deadline - now()))
        timer.resume()
        return { timer.cancel() }
      })
  }()

  static let continuous: TimerClock = {
    let origin = ContinuousClock.now
    return TimerClock(
      now: { Instant(seconds: (ContinuousClock.now - origin) / .seconds(1)) },
      schedule: { deadline, queue, fire in
        nonisolated(unsafe) let work = DispatchWorkItem(block: fire)
        let sleep = Task {
          try await Task.sleep(
            until: origin + .seconds(deadline.seconds), tolerance: .zero, clock: .continuous)
          queue.async(execute: work)
        }
        return {
          sleep.cancel()
          work.cancel()
        }
      })
  }()
}

extension TimerClock {
  func pause(for interval: TimeInterval) async {
    let (pause, continuation) = AsyncStream.makeStream(of: Void.self)
    let cancel = schedule(now() + interval, .main) { continuation.finish() }
    for await _ in pause {}
    cancel()
  }
}
