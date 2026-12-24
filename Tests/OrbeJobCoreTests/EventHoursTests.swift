import Foundation
import XCTest

@testable import OrbeJobCore

final class EventHoursTests: XCTestCase {
  private func hours(
    _ from: String? = nil, _ to: String? = nil, calendar: JobCalendar = JobCalendar()
  ) -> EventHours {
    let active = from.map {
      EventGate.ActiveHours(from: TimeOfDay($0), to: TimeOfDay(to!))
    }
    return EventHours(activeHours: active, calendar: calendar, localTimeZone: Fixture.tokyo)
  }

  private func opening(_ hours: EventHours, from text: String) -> String? {
    hours.nextOpening(from: Fixture.date(text)).map(Fixture.formatter(Fixture.tokyo).string)
  }

  func testOpensFromStartUntilEnd() {
    let hours = hours("09:00", "18:00")
    XCTAssertEqual(
      ["08:59", "09:00", "17:59", "18:00"].map {
        hours.isOpen(at: Fixture.date("2026-06-01 \($0)"))
      }, [false, true, true, false])
    XCTAssertEqual(opening(hours, from: "2026-06-01 08:59"), "2026-06-01 09:00")
    XCTAssertEqual(opening(hours, from: "2026-06-01 12:34"), "2026-06-01 12:34")
    XCTAssertEqual(opening(hours, from: "2026-06-01 18:00"), "2026-06-02 09:00")
  }

  func testHoursAcrossMidnightCloseAtTheStartOfAClosedDay() {
    // 2026-06-06 は土曜。
    let hours = hours("22:00", "06:00", calendar: Fixture.office)
    XCTAssertTrue(hours.isOpen(at: Fixture.date("2026-06-05 23:59")))
    XCTAssertFalse(hours.isOpen(at: Fixture.date("2026-06-06 00:00")))
    XCTAssertEqual(opening(hours, from: "2026-06-06 00:00"), "2026-06-08 00:00")
  }

  func testDayBoundaryKeepsTheNightInThePreviousBusinessDay() {
    var calendar = Fixture.office
    calendar.dayBoundary = TimeOfDay("04:00")
    let hours = hours("22:00", "06:00", calendar: calendar)
    XCTAssertTrue(hours.isOpen(at: Fixture.date("2026-06-06 03:59")))
    XCTAssertFalse(hours.isOpen(at: Fixture.date("2026-06-06 04:00")))
    XCTAssertEqual(opening(hours, from: "2026-06-06 04:00"), "2026-06-08 04:00")
  }

  func testNeverOpensWithoutABusinessDayInAYear() {
    let hours = hours(calendar: JobCalendar(closedWeekdays: Set(Weekday.allCases)))
    XCTAssertNil(opening(hours, from: "2026-06-01 12:00"))
  }
}
