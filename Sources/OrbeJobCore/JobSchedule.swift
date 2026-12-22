import Foundation

/// ジョブの予定（規則 1 つ）。検査を通った規則からしか作れない。
public struct JobSchedule: Equatable, Sendable {
  public enum Rule: Equatable, Sendable {
    /// 運用日で数える。
    case businessDays(BusinessDays, at: Set<TimeOfDay>)
    /// 暦の日付で照合する。
    case dates(DateRule, onClosedDay: ClosedDayPolicy)
    /// `from` を最初の刻みとして、一定の経過時間で数える。
    case interval(minutes: Int, from: Date, onClosedDay: ClosedDayPolicy)
  }

  public enum BusinessDays: Equatable, Sendable {
    case every
    /// 月初から数えて N 番目の営業日。無い月には起動しない。
    case nth(Int)
    /// 月の最後の営業日。
    case last
  }

  public enum DateRule: Equatable, Sendable {
    case weekly(Set<Weekday>, at: Set<TimeOfDay>)
    case monthly(days: Set<Int>, at: Set<TimeOfDay>)
    case cron(CronExpression)
  }

  /// 休業日に当たった回の扱い。
  public enum ClosedDayPolicy: Sendable {
    case skip, nextBusinessDay, previousBusinessDay, runAnyway
  }

  /// 間隔の起点は、秒を切り捨てて持つ。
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
      guard (1...Self.longestInterval).contains(minutes) else {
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

  private static let dayNumbers = 1...31
  private static let minutesPerDay = 24 * 60
  private static let longestInterval = 365 * minutesPerDay
}

public enum ScheduleError: Error, Equatable, Sendable {
  case noTimes
  case noWeekdays
  case noDaysOfMonth
  case dayOfMonthOutOfRange(Int)
  case businessDayOutOfRange(Int)
  case intervalOutOfRange(minutes: Int)
  /// 翌営業日・前営業日へ振り替える間隔が、1 日の整数倍でない。
  case shiftedIntervalNotWholeDays(minutes: Int)
}
