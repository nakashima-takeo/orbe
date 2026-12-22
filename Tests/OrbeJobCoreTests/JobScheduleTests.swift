import OrbeJobCore
import XCTest

/// 予定の規則から求める予定日時——日の数え方、期間の境目、タイムゾーン、拒否する規則。
///
/// 壊れると何が起きるか。ジョブが違う日や違う時刻に起動する。隣り合う期間を続けて求めると同じ回が 2 度出る、または抜ける。
/// 一度も起動しない規則や、指定の組み合わせが不正な規則が登録される。
final class JobScheduleTests: XCTestCase {
  /// 1 日の境界が 04:00 なら、02:00 の回は、暦の前日が営業日のときに起動する。日付ごとの指定も同じ数え方をする。
  func testTimesBeforeTheDayBoundaryFollowThePreviousDay() throws {
    var calendar = Fixture.office
    calendar.dayBoundary = TimeOfDay("04:00")
    let wednesday = try XCTUnwrap(CivilDate(year: 2026, month: 6, day: 17))
    calendar.overrides = [wednesday: .closed]

    XCTAssertEqual(
      try Fixture.starts(
        .businessDays(.every, at: [TimeOfDay("02:00")]), after: "2026-06-15 00:00",
        through: "2026-06-23 23:59", calendar: calendar),
      [
        "2026-06-16 02:00", "2026-06-17 02:00", "2026-06-19 02:00", "2026-06-20 02:00",
        "2026-06-23 02:00",
      ])
  }

  /// 毎月の規則は暦の 1 日に起動し、営業日かどうかだけを前日の運用日で判定する（6 月 1 日は月曜で、前日は休業日）。
  /// 営業日の規則は、第 1 営業日の深夜、つまり暦の翌日に起動する。
  func testTheDayBoundaryMovesBusinessDayRulesButNotCivilDates() throws {
    var calendar = Fixture.office
    calendar.dayBoundary = TimeOfDay("04:00")
    let times: Set = [TimeOfDay("02:00")]

    XCTAssertEqual(
      try Fixture.starts(
        .dates(.monthly(days: [1], at: times), onClosedDay: .skip), after: "2026-06-01 00:00",
        through: "2026-08-31 23:59", calendar: calendar),
      ["2026-07-01 02:00", "2026-08-01 02:00"])
    XCTAssertEqual(
      try Fixture.starts(
        .businessDays(.nth(1), at: times), after: "2026-06-01 00:00", through: "2026-08-31 23:59",
        calendar: calendar),
      ["2026-06-02 02:00", "2026-07-02 02:00", "2026-08-04 02:00"])
  }

  /// 5 月は 18 営業日なので、第 20 営業日は無い。
  func testNthAndLastBusinessDaysCountOnlyBusinessDays() throws {
    func starts(_ day: JobSchedule.BusinessDays) throws -> [String] {
      try Fixture.starts(
        .businessDays(day, at: [TimeOfDay("09:00")]), after: "2026-05-01 00:00",
        through: "2026-06-30 23:59")
    }
    XCTAssertEqual(try starts(.nth(2)), ["2026-05-07 09:00", "2026-06-02 09:00"])
    XCTAssertEqual(try starts(.nth(20)), ["2026-06-26 09:00"])
    XCTAssertEqual(try starts(.last), ["2026-05-29 09:00", "2026-06-30 09:00"])
  }

  func testDay31DoesNotRunInShorterMonths() throws {
    XCTAssertEqual(
      try Fixture.starts(
        .dates(.monthly(days: [31], at: [TimeOfDay("09:00")]), onClosedDay: .skip),
        after: "2026-01-01 00:00", through: "2026-05-31 23:59", calendar: JobCalendar()),
      ["2026-01-31 09:00", "2026-03-31 09:00", "2026-05-31 09:00"])
  }

  /// 起点が最初の回（秒は切り捨て）。休業日の回を飛ばしても、刻みは起点から数え続ける。
  func testIntervalsKeepCountingFromTheirOrigin() throws {
    let origin = Fixture.date("2026-06-19 09:00")
    let rule = JobSchedule.Rule.interval(
      minutes: 7 * 60, from: origin.addingTimeInterval(40), onClosedDay: .skip)

    XCTAssertEqual(
      try Fixture.starts(rule, after: "2026-06-18 00:00", through: "2026-06-22 23:59"),
      [
        "2026-06-19 09:00", "2026-06-19 16:00", "2026-06-19 23:00", "2026-06-22 00:00",
        "2026-06-22 07:00", "2026-06-22 14:00", "2026-06-22 21:00",
      ])
    XCTAssertEqual(
      try JobSchedule(rule).occurrences(
        after: origin.addingTimeInterval(-60), through: origin, calendar: Fixture.office,
        localTimeZone: Fixture.tokyo),
      [origin])
  }

  /// 期間は開始を含まず終了を含む。前の回の直後からの期間でも、直前 1 分だけの期間でも、その回がちょうど 1 度出る。
  func testAdjacentPeriodsNeitherRepeatNorLoseAnOccurrence() throws {
    let nine: Set = [TimeOfDay("09:00")]
    let rules: [JobSchedule.Rule] = [
      .dates(.monthly(days: [3, 4], at: nine), onClosedDay: .nextBusinessDay),
      .dates(.monthly(days: [3, 4], at: nine), onClosedDay: .previousBusinessDay),
      .interval(minutes: 50, from: Fixture.date("2026-04-30 09:10"), onClosedDay: .skip),
    ]
    for rule in rules {
      let schedule = try JobSchedule(rule)
      func occurrences(after start: Date, through end: Date) -> [Date] {
        schedule.occurrences(
          after: start, through: end, calendar: Fixture.office, localTimeZone: Fixture.tokyo)
      }
      var previous = Fixture.date("2026-04-15 00:00")
      let all = occurrences(after: previous, through: Fixture.date("2026-06-15 00:00"))
      XCTAssertGreaterThan(all.count, 2, "\(rule)")
      for occurrence in all {
        XCTAssertEqual(occurrences(after: previous, through: occurrence), [occurrence], "\(rule)")
        XCTAssertEqual(
          occurrences(after: occurrence.addingTimeInterval(-60), through: occurrence),
          [occurrence], "\(rule)")
        previous = occurrence
      }
    }
  }

  /// カレンダーのタイムゾーンを優先し、無ければ渡された Mac のタイムゾーンを使う。
  func testTheCalendarTimeZoneWinsOverTheLocalOne() throws {
    let schedule = try JobSchedule(.businessDays(.every, at: [TimeOfDay("09:00")]))
    func occurrences(_ zone: TimeZone?) -> [Date] {
      schedule.occurrences(
        after: Fixture.date("2026-06-16 00:00"), through: Fixture.date("2026-06-17 00:00"),
        calendar: JobCalendar(timeZone: zone), localTimeZone: Fixture.newYork)
    }
    XCTAssertEqual(occurrences(Fixture.tokyo), [Fixture.date("2026-06-16 09:00")])
    XCTAssertEqual(occurrences(nil), [Fixture.date("2026-06-16 09:00", in: Fixture.newYork)])
  }

  func testRejectedRulesTellTheReason() throws {
    let nine: Set = [TimeOfDay("09:00")]
    let origin = Fixture.date("2026-06-19 09:00")
    let year = 365 * 24 * 60
    let cases: [(JobSchedule.Rule, ScheduleError)] = [
      (.businessDays(.every, at: []), .noTimes),
      (.businessDays(.nth(0), at: nine), .businessDayOutOfRange(0)),
      (.businessDays(.nth(32), at: nine), .businessDayOutOfRange(32)),
      (.dates(.weekly([], at: nine), onClosedDay: .skip), .noWeekdays),
      (.dates(.weekly([.monday], at: []), onClosedDay: .skip), .noTimes),
      (.dates(.monthly(days: [], at: nine), onClosedDay: .skip), .noDaysOfMonth),
      (.dates(.monthly(days: [1, 32], at: nine), onClosedDay: .skip), .dayOfMonthOutOfRange(32)),
      (.dates(.monthly(days: [1], at: []), onClosedDay: .skip), .noTimes),
      (.interval(minutes: 0, from: origin, onClosedDay: .skip), .intervalOutOfRange(minutes: 0)),
      (
        .interval(minutes: year + 1, from: origin, onClosedDay: .skip),
        .intervalOutOfRange(minutes: year + 1)
      ),
      (
        .interval(minutes: 90, from: origin, onClosedDay: .nextBusinessDay),
        .shiftedIntervalNotWholeDays(minutes: 90)
      ),
      (
        .interval(minutes: 90, from: origin, onClosedDay: .previousBusinessDay),
        .shiftedIntervalNotWholeDays(minutes: 90)
      ),
    ]
    for (rule, expected) in cases {
      XCTAssertThrowsError(try JobSchedule(rule), "\(rule)") {
        XCTAssertEqual($0 as? ScheduleError, expected, "\(rule)")
      }
    }
    XCTAssertNoThrow(
      try JobSchedule(.interval(minutes: year, from: origin, onClosedDay: .nextBusinessDay)))
  }
}
