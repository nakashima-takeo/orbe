import Foundation
import Testing

@testable import OrbeMobile

struct RelativeTimeTests {
  let calendar: Calendar
  let now: Date

  init() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
    self.calendar = calendar
    now = try Date("2026-12-31T09:00:00+09:00", strategy: .iso8601)
  }

  @Test(
    "1 日たつまでは経過した時間、その後は暦の日の差で示す",
    arguments: [
      ("2026-12-31T08:59:01+09:00", "たった今"),
      ("2026-12-31T08:59:00+09:00", "1分前"),
      ("2026-12-31T08:00:01+09:00", "59分前"),
      ("2026-12-31T08:00:00+09:00", "1時間前"),
      ("2026-12-30T09:00:01+09:00", "23時間前"),
      ("2026-12-30T09:00:00+09:00", "昨日"),
      ("2026-12-30T00:00:00+09:00", "昨日"),
      ("2026-12-29T23:59:59+09:00", "2日前"),
    ])
  func describesElapsedTime(date: String, expected: String) throws {
    let since = try Date(date, strategy: .iso8601)
    #expect(RelativeTime.text(since: since, now: now, calendar: calendar) == expected)
  }

  @Test(
    "最後につながった時は、その日のうちは時刻、前日以前は暦の日の差で示す",
    arguments: [
      ("2026-12-31T08:59:01+09:00", "8:59"),
      ("2026-12-31T00:00:00+09:00", "0:00"),
      ("2026-12-30T23:59:59+09:00", "昨日"),
      ("2026-12-29T14:38:00+09:00", "2日前"),
    ])
  func describesLastConnection(date: String, expected: String) throws {
    let date = try Date(date, strategy: .iso8601)
    #expect(RelativeTime.clockOrDay(of: date, now: now, calendar: calendar) == expected)
  }
}
