import Foundation

public struct JobCalendar: Equatable, Sendable {
  public enum DayKind: Sendable {
    case business, closed
  }

  public var closedWeekdays: Set<Weekday>
  public var nationalHolidays: NationalHolidays?
  public var overrides: [CivilDate: DayKind]
  public var dayBoundary: TimeOfDay
  public var timeZone: TimeZone?

  public init(
    closedWeekdays: Set<Weekday> = [], nationalHolidays: NationalHolidays? = nil,
    overrides: [CivilDate: DayKind] = [:], dayBoundary: TimeOfDay = .midnight,
    timeZone: TimeZone? = nil
  ) {
    self.closedWeekdays = closedWeekdays
    self.nationalHolidays = nationalHolidays
    self.overrides = overrides
    self.dayBoundary = dayBoundary
    self.timeZone = timeZone
  }

  public func isBusinessDay(_ day: CivilDate) -> Bool {
    if let kind = overrides[day] { return kind == .business }
    return !closedWeekdays.contains(day.weekday) && nationalHolidays?.contains(day) != true
  }
}

struct OperatingClock: Equatable, Sendable {
  private let dayBoundary: TimeOfDay
  private let gregorian: Calendar

  init(_ calendar: JobCalendar, localTimeZone: TimeZone) {
    dayBoundary = calendar.dayBoundary
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone ?? localTimeZone
    self.gregorian = gregorian
  }

  func civilDate(on day: CivilDate, at time: TimeOfDay) -> CivilDate {
    time < dayBoundary ? day.advanced(by: 1) : day
  }

  func instant(on day: CivilDate, at time: TimeOfDay) -> Date {
    let timeZone = gregorian.timeZone
    let minutes = (civilDate(on: day, at: time).dayNumber * 24 + time.hour) * 60 + time.minute
    let readAsUTC = Date(timeIntervalSince1970: TimeInterval(minutes * 60))
    let offsetBefore = timeZone.secondsFromGMT(for: readAsUTC.addingTimeInterval(-86400))
    let offsetAfter = timeZone.secondsFromGMT(for: readAsUTC.addingTimeInterval(86400))
    let instantBefore = readAsUTC.addingTimeInterval(-TimeInterval(offsetBefore))
    if timeZone.secondsFromGMT(for: instantBefore) == offsetBefore { return instantBefore }
    let instantAfter = readAsUTC.addingTimeInterval(-TimeInterval(offsetAfter))
    if timeZone.secondsFromGMT(for: instantAfter) == offsetAfter { return instantAfter }
    guard let transition = timeZone.nextDaylightSavingTimeTransition(after: instantAfter) else {
      preconditionFailure("飛ばされた時刻の前後には、必ず時差の切り替えがある")
    }
    return transition
  }

  func start(of day: CivilDate) -> Date { instant(on: day, at: dayBoundary) }

  func operatingDay(containing instant: Date) -> CivilDate {
    let offset = gregorian.timeZone.secondsFromGMT(for: instant)
    let local = instant.timeIntervalSince1970 + TimeInterval(offset)
    let date = CivilDate(dayNumber: Int((local / 86400).rounded(.down)))
    return instant < start(of: date) ? date.advanced(by: -1) : date
  }

  func timeOfDay(of instant: Date) -> TimeOfDay {
    TimeOfDay(
      uncheckedHour: gregorian.component(.hour, from: instant),
      minute: gregorian.component(.minute, from: instant))
  }
}
