import OrbeJobCore
import XCTest

final class CronExpressionTests: XCTestCase {
  func testAcceptedNotationsRunAtTheTimesTheyDescribe() throws {
    func starts(_ expression: String, after: String, through: String) throws -> [String] {
      try Fixture.starts(
        .dates(.cron(try CronExpression(expression)), onClosedDay: .skip), after: after,
        through: through, calendar: JobCalendar())
    }
    XCTAssertEqual(
      try starts("*/30 9-17/8 1,15 * *", after: "2026-06-01 00:00", through: "2026-06-30 23:59"),
      [
        "2026-06-01 09:00", "2026-06-01 09:30", "2026-06-01 17:00", "2026-06-01 17:30",
        "2026-06-15 09:00", "2026-06-15 09:30", "2026-06-15 17:00", "2026-06-15 17:30",
      ])
    XCTAssertEqual(
      try starts("50/5 23 1 JAN,Dec *", after: "2026-11-01 00:00", through: "2027-02-28 23:59"),
      ["2026-12-01 23:50", "2026-12-01 23:55", "2027-01-01 23:50", "2027-01-01 23:55"])
    XCTAssertEqual(
      try starts("0 9 * * sat-7", after: "2026-06-15 00:00", through: "2026-06-21 23:59"),
      ["2026-06-20 09:00", "2026-06-21 09:00"])
    XCTAssertEqual(
      try starts("0 9 * * 0", after: "2026-06-15 00:00", through: "2026-06-21 23:59"),
      ["2026-06-21 09:00"])
    XCTAssertEqual(
      try starts("0 9 29 2 *", after: "2027-01-01 00:00", through: "2028-12-31 23:59"),
      ["2028-02-29 09:00"])
  }

  func testRejectedExpressionsTellTheReason() {
    let cases: [(String, CronError)] = [
      ("0 9 * *", .fieldCount),
      ("@daily", .fieldCount),
      ("60 * * * *", .invalidField(.minute, "60")),
      ("0 9 0 * *", .invalidField(.day, "0")),
      ("0 9 * * 8", .invalidField(.weekday, "8")),
      ("0 18-9 * * *", .invalidField(.hour, "18-9")),
      ("*/0 * * * *", .invalidField(.minute, "*/0")),
      ("1,,2 * * * *", .invalidField(.minute, "1,,2")),
      ("0 9 L * *", .invalidField(.day, "L")),
      ("0 9 ? * 1", .invalidField(.day, "?")),
      ("0 9 * * 1#2", .invalidField(.weekday, "1#2")),
      ("0 9 1 * 1", .dayAndWeekday),
      ("0 9 1-31 * 1-5", .dayAndWeekday),
      ("0 9 31 2,4 *", .neverMatches),
    ]
    for (expression, expected) in cases {
      XCTAssertThrowsError(try CronExpression(expression), expression) {
        XCTAssertEqual($0 as? CronError, expected, expression)
      }
    }
  }
}
