import Foundation

/// 日ごとに営業日か休業日かを答えるカレンダー。何も指定しなければ、毎日が営業日になる。
///
/// 営業日は運用日で数える。運用日は `dayBoundary` から次の `dayBoundary` までで、境界が 04:00 なら、暦の土曜 02:00 は
/// 金曜の運用日に属する。
public struct JobCalendar: Equatable, Sendable {
  public enum DayKind: Sendable {
    case business, closed
  }

  public var closedWeekdays: Set<Weekday>
  public var nationalHolidays: NationalHolidays?
  /// 運用日ごとの指定。休業曜日と祝日より優先する。
  public var overrides: [CivilDate: DayKind]
  public var dayBoundary: TimeOfDay
  /// nil は Mac のタイムゾーンに従う。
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

/// 運用日と日時の対応。
struct OperatingClock {
  private let dayBoundary: TimeOfDay
  private let gregorian: Calendar

  init(_ calendar: JobCalendar, localTimeZone: TimeZone) {
    dayBoundary = calendar.dayBoundary
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone ?? localTimeZone
    self.gregorian = gregorian
  }

  /// 運用日 `day` の `time` にあたる、暦の日付。
  func civilDate(on day: CivilDate, at time: TimeOfDay) -> CivilDate {
    time < dayBoundary ? day.advanced(by: 1) : day
  }

  /// 運用日 `day` の `time` の日時。夏時間で存在しない時刻は次に存在する時刻、2 度来る時刻は 1 度目。
  func instant(on day: CivilDate, at time: TimeOfDay) -> Date {
    let date = civilDate(on: day, at: time)
    // 00:00 が存在しない日があるので、正午から日の始まりを求める。
    let noon = DateComponents(year: date.year, month: date.month, day: date.day, hour: 12)
    guard let midday = gregorian.date(from: noon),
      let instant = gregorian.date(
        bySettingHour: time.hour, minute: time.minute, second: 0,
        of: gregorian.startOfDay(for: midday),
        matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    else { preconditionFailure("西暦の日付と時刻は、必ず日時に直せる") }
    return instant
  }

  func start(of day: CivilDate) -> Date { instant(on: day, at: dayBoundary) }

  func operatingDay(containing instant: Date) -> CivilDate {
    let date = CivilDate(
      dayNumber: CivilDate.dayNumber(
        year: gregorian.component(.year, from: instant),
        month: gregorian.component(.month, from: instant),
        day: gregorian.component(.day, from: instant)))
    return instant < start(of: date) ? date.advanced(by: -1) : date
  }

  func timeOfDay(of instant: Date) -> TimeOfDay {
    TimeOfDay(
      uncheckedHour: gregorian.component(.hour, from: instant),
      minute: gregorian.component(.minute, from: instant))
  }
}
