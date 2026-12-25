import Foundation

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

  static func duration(_ seconds: Int, language: Language) -> String {
    let seconds = max(0, seconds)
    if seconds < 60 { return L10n.format(.durationSeconds, language, seconds) }
    if seconds < 3_600 {
      return L10n.format(.durationMinutes, language, seconds / 60, seconds % 60)
    }
    return L10n.format(.durationHours, language, seconds / 3_600, seconds % 3_600 / 60)
  }
}
