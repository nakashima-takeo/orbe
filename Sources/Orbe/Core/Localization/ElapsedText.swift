import Foundation

/// 経過の長さ（「12分」「3時間」「2日」）と、それに「前」を付けた相対時刻（「12分前」。1 分未満は「たった今」）。1 時間未満は
/// 分、1 日未満は時間、それ以上は日。所要時間（「34 秒」「11 分 38 秒」「1 時間 5 分」）は、上の 2 つの単位で出す。
enum ElapsedText {
  static func label(since: Date, now: Date, language: Language) -> String {
    let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
    if minutes < 60 { return L10n.format(.elapsedMinutes, language, minutes) }
    if minutes < 60 * 24 { return L10n.format(.elapsedHours, language, minutes / 60) }
    return L10n.format(.elapsedDays, language, minutes / (60 * 24))
  }

  static func ago(_ date: Date, now: Date, language: Language) -> String {
    guard now.timeIntervalSince(date) >= 60 else { return L10n.string(.relativeJustNow, language) }
    return L10n.format(.relativeAgo, language, label(since: date, now: now, language: language))
  }

  /// `seconds` 秒の所要時間。1 分未満は秒、1 時間未満は分と秒、それ以上は時間と分。
  static func duration(_ seconds: Int, language: Language) -> String {
    let seconds = max(0, seconds)
    if seconds < 60 { return L10n.format(.durationSeconds, language, seconds) }
    if seconds < 3_600 {
      return L10n.format(.durationMinutes, language, seconds / 60, seconds % 60)
    }
    return L10n.format(.durationHours, language, seconds / 3_600, seconds % 3_600 / 60)
  }
}
