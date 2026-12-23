import OrbeJobCore
import XCTest

/// カレンダーの定義の書式と検証。
///
/// 壊れると何が起きるか。書いた休業日・営業日・1 日の境界と違う日にジョブが動く。書き誤ったカレンダーが登録され、すべての
/// workspace のジョブに影響する。
final class JobCalendarDefinitionTests: XCTestCase {
  private func define(_ fields: Fields) throws -> JobCalendarDefinition {
    try JobCalendarDefinition(json: JSONSerialization.data(withJSONObject: fields))
  }

  func testACalendarIsReadAndWrittenBackAsReceived() throws {
    let fields: Fields = [
      "id": "jp-business", "name": "日本の営業日", "closedWeekdays": ["sat", "sun"],
      "nationalHolidays": "japan", "closedDays": ["2026-12-29", "2026-12-30"],
      "businessDays": ["2026-12-26"], "dayBoundary": "04:00", "timeZone": "Asia/Tokyo",
    ]
    let definition = try define(fields)
    XCTAssertEqual(definition.id, "jp-business")
    XCTAssertEqual(definition.name, "日本の営業日")
    XCTAssertEqual(
      definition.calendar,
      JobCalendar(
        closedWeekdays: [.saturday, .sunday], nationalHolidays: .japan,
        overrides: [
          try XCTUnwrap(CivilDate(year: 2026, month: 12, day: 29)): .closed,
          try XCTUnwrap(CivilDate(year: 2026, month: 12, day: 30)): .closed,
          try XCTUnwrap(CivilDate(year: 2026, month: 12, day: 26)): .business,
        ], dayBoundary: TimeOfDay("04:00"), timeZone: Fixture.tokyo))
    XCTAssertEqual(
      try JSONSerialization.jsonObject(with: definition.json) as? NSDictionary,
      fields as NSDictionary)
    XCTAssertEqual(try define(["id": "always"]).calendar, JobCalendar())
  }

  /// `TimeZone` の名前の一覧に無い名前も、指すタイムゾーンが決まれば書ける。
  func testTimeZoneNamesThatPointToOneZoneAreAccepted() throws {
    for name in ["Asia/Kolkata", "Etc/UTC", "US/Pacific", "UTC", "GMT"] {
      XCTAssertEqual(
        try define(["id": "office", "timeZone": name]).calendar.timeZone,
        TimeZone(identifier: name), name)
    }
  }

  func testMistakesAreReturnedAtOnce() {
    XCTAssertThrowsError(
      try define([
        "closedWeekdays": ["saturday"], "nationalHolidays": "us",
        "closedDays": ["2026-12-26", "2026-02-30"], "businessDays": ["2026-12-26"],
        "dayBoundary": "24:00", "timeZone": "JST", "timezone": "Asia/Tokyo",
      ])
    ) {
      XCTAssertEqual(
        Set(($0 as? JobDefinitionError)?.issues.map(\.place) ?? []),
        [
          "id", "closedWeekdays[0]", "nationalHolidays", "closedDays[0]", "closedDays[1]",
          "dayBoundary", "timeZone", "timezone",
        ])
    }
  }
}
