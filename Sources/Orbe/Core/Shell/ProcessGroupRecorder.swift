import Darwin
import Foundation

final class ProcessGroupRecorder {
  private static let interval: TimeInterval = 1

  private let record: ProcessGroupRecord
  private let queue: DispatchQueue
  private let clock: TimerClock
  private var cancelUpdate: (@Sendable () -> Void)?

  init(_ record: ProcessGroupRecord, queue: DispatchQueue, clock: TimerClock) throws(POSIXError) {
    self.record = record
    self.queue = queue
    self.clock = clock
    try record.create()
    scheduleUpdate()
  }

  func update() { record.update(to: mach_absolute_time()) }

  private func scheduleUpdate() {
    cancelUpdate = clock.schedule(clock.now() + Self.interval, queue) { [weak self] in
      guard let self else { return }
      update()
      scheduleUpdate()
    }
  }

  func end() {
    cancelUpdate?()
    cancelUpdate = nil
    record.remove()
  }
}
