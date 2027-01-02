import Foundation

struct RemoteClock: Sendable {
  private let clock: TimerClock
  private let start: TimerClock.Instant
  private let origin = ContinuousClock.now

  init(_ clock: TimerClock) {
    self.clock = clock
    start = clock.now()
  }

  var now: ContinuousClock.Instant { origin + .seconds(clock.now() - start) }

  func schedule(
    _ deadline: ContinuousClock.Instant, _ queue: DispatchQueue, _ fire: @escaping () -> Void
  ) -> @Sendable () -> Void {
    clock.schedule(start + (deadline - origin) / .seconds(1), queue, fire)
  }
}
