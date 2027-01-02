import Foundation
import OrbeTestSupport

@testable import Orbe

final class ManualClock: @unchecked Sendable {
  struct Sleeper: Equatable {
    let id: Int
    let deadline: WaitClock.Instant?
  }

  struct Reservation: Equatable {
    let id: Int
    let deadline: TimerClock.Instant
    let owner: Int
  }

  struct Timers {
    let id: Int
    let clock: TimerClock
  }

  private struct Parked {
    let deadline: WaitClock.Instant?
    let unpark: @Sendable () -> Void
    var expired = false
  }

  private struct Armed {
    let deadline: TimerClock.Instant
    let owner: Int
    let queue: DispatchQueue
    let fire: () -> Void
  }

  private struct Time {
    var wait: WaitClock.Instant
    var timer: TimerClock.Instant
  }

  private let lock = NSLock()
  private var current = Time(wait: WaitClock.wall.now(), timer: TimerClock.uptime.now())
  private var sleepers: [Int: Parked] = [:]
  private var reservations: [Int: Armed] = [:]
  private var nextID = 0
  private var reads = 0

  var now: WaitClock.Instant { lock.withLock { current.wait } }

  var timerNow: TimerClock.Instant { lock.withLock { current.timer } }

  var readings: Int { lock.withLock { reads } }

  var asleep: [Sleeper] {
    lock.withLock {
      sleepers.sorted { $0.key < $1.key }.filter { !$0.value.expired }
        .map { Sleeper(id: $0.key, deadline: $0.value.deadline) }
    }
  }

  var sleepingDeadlines: [WaitClock.Instant?] { asleep.map(\.deadline) }

  func isAsleep(_ sleeper: Sleeper) -> Bool {
    lock.withLock { sleepers[sleeper.id].map { !$0.expired } ?? false }
  }

  var scheduled: [Reservation] {
    lock.withLock {
      reservations.sorted { $0.key < $1.key }.map {
        Reservation(id: $0.key, deadline: $0.value.deadline, owner: $0.value.owner)
      }
    }
  }

  func isScheduled(_ reservation: Reservation) -> Bool {
    lock.withLock { reservations[reservation.id] != nil }
  }

  var waits: WaitClock {
    WaitClock(
      now: { [self] in
        lock.withLock {
          reads += 1
          return current.wait
        }
      },
      sleep: { [self] deadline, park, unpark in
        let id = lock.withLock { () -> Int? in
          if let deadline, deadline <= current.wait { return nil }
          nextID += 1
          sleepers[nextID] = Parked(deadline: deadline, unpark: unpark)
          return nextID
        }
        guard let id else { return park(0) }
        _ = park(nil)
        return lock.withLock { sleepers.removeValue(forKey: id)?.expired == false }
      })
  }

  func makeTimers() -> Timers {
    let owner = lock.withLock { () -> Int in
      nextID += 1
      return nextID
    }
    let clock = TimerClock(
      now: { [self] in
        lock.withLock {
          reads += 1
          return current.timer
        }
      },
      schedule: { [self] deadline, queue, fire in
        let id = lock.withLock { () -> Int in
          nextID += 1
          reservations[nextID] = Armed(deadline: deadline, owner: owner, queue: queue, fire: fire)
          return nextID
        }
        return { [self] in _ = lock.withLock { reservations.removeValue(forKey: id) } }
      })
    return Timers(id: owner, clock: clock)
  }

  @discardableResult
  func advance(by seconds: TimeInterval) -> Int {
    advance { Time(wait: $0.wait + seconds, timer: $0.timer + seconds) } ?? 0
  }

  @discardableResult
  func advance(to instant: WaitClock.Instant) -> Int {
    advance { Time(wait: instant, timer: $0.timer + (instant - $0.wait)) } ?? 0
  }

  @discardableResult
  func advance(to instant: TimerClock.Instant) -> Int {
    advance { Time(wait: $0.wait + (instant - $0.timer), timer: instant) } ?? 0
  }

  @discardableResult
  func advance(ifNextDeadlineIsAfter interval: TimeInterval) -> Int? {
    advance { [self] time in
      let deadline = time.wait + interval
      let next = sleepers.values.filter { !$0.expired }.compactMap(\.deadline).min()
      return next == deadline ? Time(wait: deadline, timer: time.timer + interval) : nil
    }
  }

  private enum Step {
    case run(id: Int, queue: DispatchQueue)
    case wake([@Sendable () -> Void])
  }

  private func advance(_ target: (Time) -> Time?) -> Int? {
    var goal: Time?
    var fired = 0
    while true {
      let step = lock.withLock { () -> Step? in
        guard let end = goal ?? target(current) else { return nil }
        goal = end
        if let (id, due) = reservations.filter({ $0.value.deadline <= end.timer })
          .min(by: { ($0.value.deadline, $0.key) < ($1.value.deadline, $1.key) })
        {
          if current.timer < due.deadline {
            current = Time(wait: current.wait + (due.deadline - current.timer), timer: due.deadline)
          }
          return .run(id: id, queue: due.queue)
        }
        current = Time(wait: max(current.wait, end.wait), timer: max(current.timer, end.timer))
        return .wake(expireDueSleepers())
      }
      switch step {
      case nil: return nil
      case .wake(let woken):
        for unpark in woken { unpark() }
        return woken.count + fired
      case .run(let id, let queue):
        if run(id, on: queue) { fired += 1 }
      }
    }
  }

  private func expireDueSleepers() -> [@Sendable () -> Void] {
    var woken: [@Sendable () -> Void] = []
    for (id, sleeper) in sleepers where !sleeper.expired {
      guard let deadline = sleeper.deadline, deadline <= current.wait else { continue }
      sleepers[id]?.expired = true
      woken.append(sleeper.unpark)
    }
    return woken
  }

  private func run(_ id: Int, on queue: DispatchQueue) -> Bool {
    let run = { [self] in
      guard let fire = lock.withLock({ reservations.removeValue(forKey: id)?.fire }) else {
        return false
      }
      fire()
      return true
    }
    return queue === DispatchQueue.main && Thread.isMainThread ? run() : queue.sync(execute: run)
  }

  @discardableResult
  func awaitSleeper(until deadline: WaitClock.Instant?, timeout: TimeInterval = 10) -> Sleeper? {
    awaitSleeper(timeout: timeout) { $0.deadline == deadline }
  }

  func awaitSleeper(timeout: TimeInterval = 10, where match: (Sleeper) -> Bool) -> Sleeper? {
    var found: Sleeper?
    waitUntil(timeout) {
      found = asleep.first(where: match)
      return found != nil
    }
    return found
  }

  func awaitReservation(
    timeout: TimeInterval = 10, where match: (Reservation) -> Bool = { _ in true }
  ) -> Reservation? {
    var found: Reservation?
    waitUntil(timeout) {
      found = scheduled.first(where: match)
      return found != nil
    }
    return found
  }
}

extension ManualClock {
  // やり直しまでの間が始まるのを待ってから、その分だけ進める。
  @MainActor
  func passPause(
    _ seconds: TimeInterval, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { scheduled.contains { $0.deadline == timerNow + seconds } },
      "\(seconds) 秒の間を空ける", file: file, line: line)
    advance(by: seconds)
  }
}
