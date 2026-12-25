import Foundation
import OrbeJobCore

enum Fixture {
  static let tokyo = TimeZone(identifier: "Asia/Tokyo")!
  static let newYork = TimeZone(identifier: "America/New_York")!
  static let office = JobCalendar(
    closedWeekdays: [.saturday, .sunday], nationalHolidays: .japan)

  static func date(_ text: String, in zone: TimeZone = tokyo) -> Date {
    formatter(zone).date(from: text)!
  }

  static func formatter(_ zone: TimeZone, _ format: String = "yyyy-MM-dd HH:mm") -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.dateFormat = format
    return formatter
  }

  static func starts(
    _ rule: JobSchedule.Rule, after: String, through: String, calendar: JobCalendar = office,
    in zone: TimeZone = tokyo, format: String = "yyyy-MM-dd HH:mm"
  ) throws -> [String] {
    try JobSchedule(rule).occurrences(
      after: date(after, in: zone), through: date(through, in: zone), calendar: calendar,
      localTimeZone: zone
    ).map(formatter(zone, format).string(from:))
  }
}

extension TimeOfDay {
  init(_ text: String) {
    let parts = text.split(separator: ":").compactMap { Int($0) }
    self.init(hour: parts[0], minute: parts[1])!
  }
}
