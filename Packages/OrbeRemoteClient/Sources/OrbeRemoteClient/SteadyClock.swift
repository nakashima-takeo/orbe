// 時計を、スリープの間も進む時刻として読む。
struct SteadyClock: Sendable {
  private let clock: any Clock<Duration>
  private let elapsed: @Sendable () -> Duration
  private let origin = ContinuousClock.now

  init(_ clock: some Clock<Duration>) {
    let start = clock.now
    self.clock = clock
    elapsed = { start.duration(to: clock.now) }
  }

  var now: ContinuousClock.Instant { origin + elapsed() }

  func sleep(for duration: Duration) async throws { try await clock.sleep(for: duration) }

  func sleep(until deadline: ContinuousClock.Instant) async throws {
    try await sleep(for: deadline - now)
  }
}

extension SteadyClock {
  @MainActor func run(
    after duration: Duration, _ action: @escaping @MainActor () -> Void
  ) -> Task<Void, Never> {
    Task {
      do { try await sleep(for: duration) } catch { return }
      if !Task.isCancelled { action() }
    }
  }
}
