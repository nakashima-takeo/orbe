import Foundation

enum RelativeTime {
  static func text(since date: Date, now: Date, calendar: Calendar = .current) -> String {
    let minutes = Int(now.timeIntervalSince(date) / 60)
    if minutes < 1 { return "たった今" }
    if minutes < 60 { return "\(minutes)分前" }
    if minutes < 60 * 24 { return "\(minutes / 60)時間前" }
    return dayText(since: date, now: now, calendar)
  }

  static func clockOrDay(of date: Date, now: Date, calendar: Calendar = .current) -> String {
    guard calendar.isDate(date, inSameDayAs: now) else {
      return dayText(since: date, now: now, calendar)
    }
    let time = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%d:%02d", time.hour ?? 0, time.minute ?? 0)
  }

  private static func dayText(since date: Date, now: Date, _ calendar: Calendar) -> String {
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
      ).day ?? 0
    return days <= 1 ? "昨日" : "\(days)日前"
  }
}
