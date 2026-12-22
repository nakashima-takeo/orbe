import OrbeJobCore
import XCTest

/// 休業日に当たった回の扱い。
extension JobScheduleTests {
  /// 2026-05-03（日）から 5 月 6 日（水）までは、日曜と祝日が続く。6 月 3 日は営業日。
  func testEachPolicyDecidesWhereAClosedDayOccurrenceRuns() throws {
    let cases: [(JobSchedule.ClosedDayPolicy, [String])] = [
      (.skip, ["2026-06-03 09:00"]),
      (.nextBusinessDay, ["2026-05-07 09:00", "2026-06-03 09:00"]),
      (.previousBusinessDay, ["2026-05-01 09:00", "2026-06-03 09:00"]),
      (.runAnyway, ["2026-05-03 09:00", "2026-06-03 09:00"]),
    ]
    for (policy, expected) in cases {
      XCTAssertEqual(
        try Fixture.starts(
          .dates(.monthly(days: [3], at: [TimeOfDay("09:00")]), onClosedDay: policy),
          after: "2026-05-01 00:00", through: "2026-06-30 23:59"),
        expected, "\(policy)")
    }
  }

  func testOccurrencesThatLandOnTheSameTimeRunOnce() throws {
    XCTAssertEqual(
      try Fixture.starts(
        .dates(
          .weekly([.saturday, .sunday, .monday], at: [TimeOfDay("18:00"), TimeOfDay("09:00")]),
          onClosedDay: .nextBusinessDay),
        after: "2026-06-19 00:00", through: "2026-06-23 23:59"),
      ["2026-06-22 09:00", "2026-06-22 18:00"])
  }

  /// 振替先の運用日の、元の時刻に起動する。境界が 04:00 なら、月曜へ振り替えた 02:00 の回は暦の火曜 02:00。
  func testShiftedOccurrencesKeepTheirTime() throws {
    var calendar = Fixture.office
    calendar.dayBoundary = TimeOfDay("04:00")
    XCTAssertEqual(
      try Fixture.starts(
        .dates(.weekly([.sunday], at: [TimeOfDay("02:00")]), onClosedDay: .nextBusinessDay),
        after: "2026-06-17 00:00", through: "2026-06-30 23:59", calendar: calendar),
      ["2026-06-23 02:00", "2026-06-30 02:00"])
    XCTAssertEqual(
      try Fixture.starts(
        .interval(
          minutes: 14 * 24 * 60, from: Fixture.date("2026-06-20 09:00"),
          onClosedDay: .nextBusinessDay),
        after: "2026-06-15 00:00", through: "2026-07-10 23:59"),
      ["2026-06-22 09:00", "2026-07-06 09:00"])
  }

  /// 営業日が 2026-12-25 だけのカレンダー。31 日離れた回までが振り替わる。
  func testShiftsReachAtMost31Days() throws {
    let only = try XCTUnwrap(CivilDate(year: 2026, month: 12, day: 25))
    let calendar = JobCalendar(
      closedWeekdays: Set(Weekday.allCases), overrides: [only: .business])
    func starts(_ expression: String, _ policy: JobSchedule.ClosedDayPolicy) throws -> [String] {
      try Fixture.starts(
        .dates(.cron(try CronExpression(expression)), onClosedDay: policy),
        after: "2026-10-01 00:00", through: "2027-03-31 23:59", calendar: calendar)
    }
    XCTAssertEqual(try starts("0 9 24 11 *", .nextBusinessDay), ["2026-12-25 09:00"])
    XCTAssertEqual(try starts("0 9 23 11 *", .nextBusinessDay), [])
    XCTAssertEqual(try starts("0 9 25 1 *", .previousBusinessDay), ["2026-12-25 09:00"])
    XCTAssertEqual(try starts("0 9 26 1 *", .previousBusinessDay), [])
  }
}
