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
struct OperatingClock: Equatable, Sendable {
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
    let timeZone = gregorian.timeZone
    let minutes = (civilDate(on: day, at: time).dayNumber * 24 + time.hour) * 60 + time.minute
    let readAsUTC = Date(timeIntervalSince1970: TimeInterval(minutes * 60))
    // readAsUTC から時差を引けば日時になるが、時差は日時が決まるまで分からない。時差は 1 日に満たないので、求める日時は
    // readAsUTC の前後 1 日以内にあり、その間で時差が切り替わるなら、切り替えの前と後の時差は両端で読める。
    let offsetBefore = timeZone.secondsFromGMT(for: readAsUTC.addingTimeInterval(-86400))
    let offsetAfter = timeZone.secondsFromGMT(for: readAsUTC.addingTimeInterval(86400))
    // 2 度来る時刻はどちらの時差でも成り立つので、1 度目になる切り替え前の時差から試す。
    let instantBefore = readAsUTC.addingTimeInterval(-TimeInterval(offsetBefore))
    if timeZone.secondsFromGMT(for: instantBefore) == offsetBefore { return instantBefore }
    let instantAfter = readAsUTC.addingTimeInterval(-TimeInterval(offsetAfter))
    if timeZone.secondsFromGMT(for: instantAfter) == offsetAfter { return instantAfter }
    // どちらの時差でも成り立たない時刻は、切り替えで飛ばされている。次に存在する時刻は、切り替えの瞬間。
    guard let transition = timeZone.nextDaylightSavingTimeTransition(after: instantAfter) else {
      preconditionFailure("飛ばされた時刻の前後には、必ず時差の切り替えがある")
    }
    return transition
  }

  func start(of day: CivilDate) -> Date { instant(on: day, at: dayBoundary) }

  func operatingDay(containing instant: Date) -> CivilDate {
    // `Calendar` の年は紀元を含まないので、紀元前 1 年と西暦 1 年を見分けられない。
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
