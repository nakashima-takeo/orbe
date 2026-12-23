import OrbeJobCore
import XCTest

/// 営業日の判定——日本の祝日の計算と、日付ごとの指定の優先。
///
/// 壊れると何が起きるか。祝日にジョブが起動する、または営業日に起動しない。計算の誤りを日付ごとの指定で直せない。
final class JobCalendarTests: XCTestCase {
  /// 内閣府が公表した「国民の祝日・休日」。
  private static let announced = [
    2022: "01-01 01-10 02-11 02-23 03-21 04-29 05-03 05-04 05-05 07-18 08-11 09-19 09-23 10-10"
      + " 11-03 11-23",
    2023: "01-01 01-02 01-09 02-11 02-23 03-21 04-29 05-03 05-04 05-05 07-17 08-11 09-18 09-23"
      + " 10-09 11-03 11-23",
    2024: "01-01 01-08 02-11 02-12 02-23 03-20 04-29 05-03 05-04 05-05 05-06 07-15 08-11 08-12"
      + " 09-16 09-22 09-23 10-14 11-03 11-04 11-23",
    2025: "01-01 01-13 02-11 02-23 02-24 03-20 04-29 05-03 05-04 05-05 05-06 07-21 08-11 09-15"
      + " 09-23 10-13 11-03 11-23 11-24",
    2026: "01-01 01-12 02-11 02-23 03-20 04-29 05-03 05-04 05-05 05-06 07-20 08-11 09-21 09-22"
      + " 09-23 10-12 11-03 11-23",
    2027: "01-01 01-11 02-11 02-23 03-21 03-22 04-29 05-03 05-04 05-05 07-19 08-11 09-20 09-23"
      + " 10-11 11-03 11-23",
  ]

  func testJapaneseHolidaysMatchTheOfficialAnnouncement() throws {
    let calendar = JobCalendar(nationalHolidays: .japan)
    for (year, expected) in Self.announced {
      let first = try XCTUnwrap(CivilDate(year: year, month: 1, day: 1))
      let last = try XCTUnwrap(CivilDate(year: year, month: 12, day: 31))
      let closed = (first...last).filter { !calendar.isBusinessDay($0) }
        .map { String(format: "%02d-%02d", $0.month, $0.day) }
      XCTAssertEqual(closed.joined(separator: " "), expected, "\(year)")
    }
  }

  func testDateOverridesWinOverClosedWeekdaysAndHolidays() throws {
    let saturday = try XCTUnwrap(CivilDate(year: 2026, month: 6, day: 20))
    let holiday = try XCTUnwrap(CivilDate(year: 2026, month: 7, day: 20))
    let weekday = try XCTUnwrap(CivilDate(year: 2026, month: 12, day: 29))
    var calendar = Fixture.office
    XCTAssertEqual([saturday, holiday, weekday].map(calendar.isBusinessDay), [false, false, true])

    calendar.overrides = [saturday: .business, holiday: .business, weekday: .closed]
    XCTAssertEqual([saturday, holiday, weekday].map(calendar.isBusinessDay), [true, true, false])
  }

  /// 書き間違えた日付の指定が、別の日の指定として通らない。
  func testDatesAndTimesThatDoNotExistCannotBeMade() {
    XCTAssertNil(CivilDate(year: 2026, month: 2, day: 29))
    XCTAssertNotNil(CivilDate(year: 2028, month: 2, day: 29))
    XCTAssertNil(CivilDate(year: 2026, month: 13, day: 1))
    XCTAssertNil(TimeOfDay(hour: 24, minute: 0))
  }
}
