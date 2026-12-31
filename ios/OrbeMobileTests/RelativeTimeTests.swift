import Foundation
import Testing

@testable import OrbeMobile

struct RelativeTimeTests {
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
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
    let now = try Date("2026-12-31T09:00:00+09:00", strategy: .iso8601)
    let since = try Date(date, strategy: .iso8601)
    #expect(RelativeTime.text(since: since, now: now, calendar: calendar) == expected)
  }
}
