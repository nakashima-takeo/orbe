/// 西暦の日付。時刻もタイムゾーンも持たない。
public struct CivilDate: Hashable, Strideable, Sendable {
  public let year: Int
  public let month: Int
  public let day: Int

  /// 実在しない日付と、1〜9999 年の外は nil。
  public init?(year: Int, month: Int, day: Int) {
    guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else {
      return nil
    }
    self.init(dayNumber: Self.dayNumber(year: year, month: month, day: day))
    guard self.month == month else { return nil }
  }

  /// `dayNumber` は 1970-01-01 からの日数。
  init(dayNumber: Int) {
    // 3 月始まりの年で数える（閏日が年の最後に来て、月の日数が 1 つの式で書ける）。
    let shifted = dayNumber + Self.daysBeforeEpoch
    let era = Self.floorDivide(shifted, Self.daysPerEra)
    let dayOfEra = shifted - era * Self.daysPerEra
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let monthFromMarch = (5 * dayOfYear + 2) / 153
    day = dayOfYear - (153 * monthFromMarch + 2) / 5 + 1
    month = monthFromMarch < 10 ? monthFromMarch + 3 : monthFromMarch - 9
    year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
  }

  var dayNumber: Int { Self.dayNumber(year: year, month: month, day: day) }

  static func dayNumber(year: Int, month: Int, day: Int) -> Int {
    let yearFromMarch = month <= 2 ? year - 1 : year
    let era = floorDivide(yearFromMarch, 400)
    let yearOfEra = yearFromMarch - era * 400
    let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * daysPerEra + dayOfEra - daysBeforeEpoch
  }

  public var weekday: Weekday {
    let daysFromSunday = dayNumber + Weekday.thursday.rawValue
    return Weekday.allCases[daysFromSunday - Self.floorDivide(daysFromSunday, 7) * 7]
  }

  public func distance(to other: CivilDate) -> Int { other.dayNumber - dayNumber }

  public func advanced(by days: Int) -> CivilDate { CivilDate(dayNumber: dayNumber + days) }

  private static let daysPerEra = 146_097
  /// 0000-03-01 から 1970-01-01 までの日数。
  private static let daysBeforeEpoch = 719_468

  private static func floorDivide(_ value: Int, _ divisor: Int) -> Int {
    (value >= 0 ? value : value - divisor + 1) / divisor
  }
}

public enum Weekday: Int, CaseIterable, Sendable {
  case sunday, monday, tuesday, wednesday, thursday, friday, saturday
}

/// 1 日の中の時刻（分単位）。
public struct TimeOfDay: Hashable, Comparable, Sendable {
  public let hour: Int
  public let minute: Int

  /// 00:00〜23:59 の外は nil。
  public init?(hour: Int, minute: Int) {
    guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
    self.init(uncheckedHour: hour, minute: minute)
  }

  init(uncheckedHour hour: Int, minute: Int) {
    self.hour = hour
    self.minute = minute
  }

  public static let midnight = TimeOfDay(uncheckedHour: 0, minute: 0)

  public static func < (lhs: TimeOfDay, rhs: TimeOfDay) -> Bool {
    (lhs.hour, lhs.minute) < (rhs.hour, rhs.minute)
  }
}
