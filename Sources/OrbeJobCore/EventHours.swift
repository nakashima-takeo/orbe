import Foundation

public struct EventHours: Equatable, Sendable {
  private let activeHours: EventGate.ActiveHours?
  private let calendar: JobCalendar
  private let clock: OperatingClock

  private static let horizon = 366

  init(activeHours: EventGate.ActiveHours?, calendar: JobCalendar, localTimeZone: TimeZone) {
    self.activeHours = activeHours
    self.calendar = calendar
    clock = OperatingClock(calendar, localTimeZone: localTimeZone)
  }

  func isOpen(at instant: Date) -> Bool {
    calendar.isBusinessDay(clock.operatingDay(containing: instant))
      && activeHours?.contains(clock.timeOfDay(of: instant)) != false
  }

  func nextOpening(from instant: Date) -> Date? {
    if isOpen(at: instant) { return instant }
    let today = clock.operatingDay(containing: instant)
    for offset in 0...Self.horizon {
      let day = today.advanced(by: offset)
      guard calendar.isBusinessDay(day) else { continue }
      let candidates =
        [clock.start(of: day)] + (activeHours.map { [clock.instant(on: day, at: $0.from)] } ?? [])
      if let opening = candidates.filter({ $0 > instant && isOpen(at: $0) }).min() {
        return opening
      }
    }
    return nil
  }
}

extension EventGate.ActiveHours {
  func contains(_ time: TimeOfDay) -> Bool {
    from < to ? from <= time && time < to : from <= time || time < to
  }
}
