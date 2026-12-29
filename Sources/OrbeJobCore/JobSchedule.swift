import Foundation

public struct JobSchedule: Equatable, Sendable {
  public enum Rule: Equatable, Sendable {
    case businessDays(BusinessDays, at: Set<TimeOfDay>)
    case dates(DateRule, onClosedDay: ClosedDayPolicy)
    case interval(minutes: Int, from: Date, onClosedDay: ClosedDayPolicy)
  }

  public enum BusinessDays: Equatable, Sendable {
    case every
    case nth(Int)
    case last
  }

  public enum DateRule: Equatable, Sendable {
    case weekly(Set<Weekday>, at: Set<TimeOfDay>)
    case monthly(days: Set<Int>, at: Set<TimeOfDay>)
    case cron(CronExpression)
  }

  public enum ClosedDayPolicy: String, CaseIterable, Sendable {
    case skip, nextBusinessDay, previousBusinessDay, runAnyway
  }

  public let rule: Rule

  public init(_ rule: Rule) throws(ScheduleError) {
    switch rule {
    case .businessDays(let businessDays, let times):
      guard !times.isEmpty else { throw .noTimes }
      if case .nth(let n) = businessDays, !Self.dayNumbers.contains(n) {
        throw .businessDayOutOfRange(n)
      }
      self.rule = rule
    case .dates(let dates, _):
      try Self.validate(dates)
      self.rule = rule
    case .interval(let minutes, let origin, let policy):
      guard Self.intervals.contains(minutes) else {
        throw .intervalOutOfRange(minutes: minutes)
      }
      let shifts = policy == .nextBusinessDay || policy == .previousBusinessDay
      guard !shifts || minutes.isMultiple(of: Self.minutesPerDay) else {
        throw .shiftedIntervalNotWholeDays(minutes: minutes)
      }
      let wholeMinutes = (origin.timeIntervalSinceReferenceDate / 60).rounded(.down)
      self.rule = .interval(
        minutes: minutes, from: Date(timeIntervalSinceReferenceDate: wholeMinutes * 60),
        onClosedDay: policy)
    }
  }

  private static func validate(_ dates: DateRule) throws(ScheduleError) {
    switch dates {
    case .weekly(let weekdays, let times):
      guard !weekdays.isEmpty else { throw .noWeekdays }
      guard !times.isEmpty else { throw .noTimes }
    case .monthly(let days, let times):
      guard !days.isEmpty else { throw .noDaysOfMonth }
      if let day = days.sorted().first(where: { !dayNumbers.contains($0) }) {
        throw .dayOfMonthOutOfRange(day)
      }
      guard !times.isEmpty else { throw .noTimes }
    case .cron:
      break
    }
  }

  static let dayNumbers = 1...31
  private static let minutesPerDay = 24 * 60
  static let intervals = 1...365 * minutesPerDay
}

public enum ScheduleError: Error, Equatable, Sendable {
  case noTimes
  case noWeekdays
  case noDaysOfMonth
  case dayOfMonthOutOfRange(Int)
  case businessDayOutOfRange(Int)
  case intervalOutOfRange(minutes: Int)
  case shiftedIntervalNotWholeDays(minutes: Int)
}
