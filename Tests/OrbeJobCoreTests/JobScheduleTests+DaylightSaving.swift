import OrbeJobCore
import XCTest

/// 夏時間の切り替え日の予定日時。時差データの版で結果が変わらないよう、過去の切り替え日で確かめる。
extension JobScheduleTests {
  /// 存在しない時刻は、次に存在する時刻になる。
  func testTimesSkippedByDaylightSavingRunAtTheNextExistingTime() throws {
    func starts(_ time: String, on day: String, in id: String) throws -> [String] {
      let zone = try XCTUnwrap(TimeZone(identifier: id))
      let parts = day.split(separator: "-").compactMap { Int($0) }
      let date = try XCTUnwrap(CivilDate(year: parts[0], month: parts[1], day: parts[2]))
      // 切り替え日だけを営業日にして、前後の日の回と区別する。
      let calendar = JobCalendar(
        closedWeekdays: Set(Weekday.allCases), overrides: [date: .business])
      return try Fixture.starts(
        .businessDays(.every, at: [TimeOfDay(time)]), after: "2025-01-01 00:00",
        through: "2025-12-31 00:00", calendar: calendar, in: zone)
    }
    XCTAssertEqual(
      try starts("02:30", on: "2025-03-09", in: "America/New_York"), ["2025-03-09 03:00"])
    // 日の始まりの 00:00 が無い地域。
    XCTAssertEqual(try starts("00:00", on: "2025-04-25", in: "Africa/Cairo"), ["2025-04-25 01:00"])
    // 日の終わりの 23 時台が無い地域。
    for zone in ["America/Nuuk", "America/Scoresbysund"] {
      XCTAssertEqual(try starts("23:30", on: "2025-03-29", in: zone), ["2025-03-30 00:00"], zone)
    }
    // 30 分だけずれる地域。
    XCTAssertEqual(
      try starts("02:00", on: "2025-10-05", in: "Australia/Lord_Howe"), ["2025-10-05 02:30"])
  }

  /// 2 度来る時刻は 1 度目だけに起動する。経過時間で数える間隔は、両方に起動する。
  func testTimesRepeatedByDaylightSavingRunOnceExceptForIntervals() throws {
    func starts(_ rule: JobSchedule.Rule) throws -> [String] {
      try Fixture.starts(
        rule, after: "2025-11-02 00:00", through: "2025-11-02 02:30", calendar: JobCalendar(),
        in: Fixture.newYork, format: "HH:mm xxx")
    }
    XCTAssertEqual(
      try starts(.businessDays(.every, at: [TimeOfDay("01:30")])), ["01:30 -04:00"])
    XCTAssertEqual(
      try starts(
        .interval(
          minutes: 60, from: Fixture.date("2025-11-01 00:30", in: Fixture.newYork),
          onClosedDay: .skip)),
      ["00:30 -04:00", "01:30 -04:00", "01:30 -05:00", "02:30 -05:00"])
  }
}
