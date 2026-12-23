import Foundation

extension JobSchedule {
  /// `start` より後、`end` 以前の予定日時（昇順・重複なし）。`localTimeZone` は、カレンダーにタイムゾーンの指定が無いときに使う。
  public func occurrences(
    after start: Date, through end: Date, calendar: JobCalendar, localTimeZone: TimeZone
  ) -> [Date] {
    guard start < end else { return [] }
    let clock = OperatingClock(calendar, localTimeZone: localTimeZone)
    let planner = OccurrencePlanner(rule: rule, calendar: calendar, clock: clock)
    // 存在しない時刻の回は次の運用日へずれ込むことがあるので、前後に 1 日広げて日時で絞る。
    let firstDay = clock.operatingDay(containing: start).advanced(by: -1)
    let lastDay = clock.operatingDay(containing: end).advanced(by: 1)
    let instants = (firstDay...lastDay).lazy.flatMap(planner.starts(on:))
      .filter { start < $0 && $0 <= end }
    return Set(instants).sorted()
  }
}

/// 運用日ごとに、そこで起動する回を求める。
private struct OccurrencePlanner {
  let calendar: JobCalendar
  let clock: OperatingClock
  private let source: Source

  /// 日付の規則は、月・日・曜日・時刻の「すべて一致」の形に揃える。
  private enum Source {
    case businessDays(JobSchedule.BusinessDays, [TimeOfDay])
    case pattern(DatePattern, JobSchedule.ClosedDayPolicy)
    case interval(TimeInterval, from: Date, JobSchedule.ClosedDayPolicy)
  }

  /// 振替先を探す日数。
  private static let shiftLimit = 31

  init(rule: JobSchedule.Rule, calendar: JobCalendar, clock: OperatingClock) {
    self.calendar = calendar
    self.clock = clock
    source =
      switch rule {
      case .businessDays(let businessDays, let times): .businessDays(businessDays, Array(times))
      case .dates(let dates, let policy): .pattern(DatePattern(dates), policy)
      case .interval(let minutes, let origin, let policy):
        .interval(TimeInterval(minutes * 60), from: origin, policy)
      }
  }

  /// 運用日 `day` に起動する回。`day` 自身の回と、`day` へ振り替わる休業日の回。
  func starts(on day: CivilDate) -> [Date] {
    switch source {
    case .businessDays(let businessDays, let times):
      guard calendar.isBusinessDay(day), isSelected(day, by: businessDays) else { return [] }
      return times.map { clock.instant(on: day, at: $0) }
    case .pattern(let pattern, let policy):
      return originalDays(settlingOn: day, policy).flatMap { originalDay in
        times(of: pattern, on: originalDay).map { clock.instant(on: day, at: $0) }
      }
    case .interval(let step, let origin, let policy):
      return originalDays(settlingOn: day, policy).flatMap { originalDay in
        let instants = instants(every: step, from: origin, on: originalDay)
        // `day` 自身の回は時刻から組み立て直さない。夏時間で 2 度来る時刻の 2 度目が失われるため。
        return originalDay == day
          ? instants : instants.map { clock.instant(on: day, at: clock.timeOfDay(of: $0)) }
      }
    }
  }

  /// `day` に起動する回の、元の運用日。
  private func originalDays(
    settlingOn day: CivilDate, _ policy: JobSchedule.ClosedDayPolicy
  ) -> [CivilDate] {
    let direction: Int
    switch policy {
    case .runAnyway: return [day]
    case .skip: return calendar.isBusinessDay(day) ? [day] : []
    case .nextBusinessDay: direction = -1
    case .previousBusinessDay: direction = 1
    }
    guard calendar.isBusinessDay(day) else { return [] }
    let closedDays = (1...Self.shiftLimit).lazy.map { day.advanced(by: direction * $0) }
      .prefix { !calendar.isBusinessDay($0) }
    return [day] + closedDays
  }

  private func isSelected(_ day: CivilDate, by businessDays: JobSchedule.BusinessDays) -> Bool {
    switch businessDays {
    case .every: return true
    case .nth(let n):
      let monthToDate = (0..<day.day).lazy.map { day.advanced(by: -$0) }
      return monthToDate.filter(calendar.isBusinessDay).count == n
    case .last:
      let restOfMonth = (1...31).lazy.map { day.advanced(by: $0) }.prefix { $0.month == day.month }
      return !restOfMonth.contains(where: calendar.isBusinessDay)
    }
  }

  private func times(of pattern: DatePattern, on day: CivilDate) -> [TimeOfDay] {
    pattern.times.filter { pattern.matches(clock.civilDate(on: day, at: $0)) }
  }

  private func instants(every step: TimeInterval, from origin: Date, on day: CivilDate) -> [Date] {
    let start = clock.start(of: day)
    let end = clock.start(of: day.advanced(by: 1))
    let first = max(0, (start.timeIntervalSince(origin) / step).rounded(.up))
    return Array(stride(from: origin.addingTimeInterval(first * step), to: end, by: step))
  }
}

/// 毎週・毎月・cron の規則を、暦の月・日・曜日と時刻の「すべて一致」に直したもの。
private struct DatePattern {
  private var months = Set(1...12)
  private var days = Set(1...31)
  private var weekdays = Set(Weekday.allCases)
  let times: [TimeOfDay]

  init(_ dates: JobSchedule.DateRule) {
    switch dates {
    case .weekly(let weekdays, let times):
      self.weekdays = weekdays
      self.times = Array(times)
    case .monthly(let days, let times):
      self.days = days
      self.times = Array(times)
    case .cron(let cron):
      months = cron.months
      days = cron.days
      weekdays = cron.weekdays
      times = cron.hours.flatMap { hour in
        cron.minutes.map { TimeOfDay(uncheckedHour: hour, minute: $0) }
      }
    }
  }

  func matches(_ date: CivilDate) -> Bool {
    months.contains(date.month) && days.contains(date.day) && weekdays.contains(date.weekday)
  }
}
