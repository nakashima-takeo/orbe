public enum NationalHolidays: String, CaseIterable, Sendable {
  case japan

  func contains(_ day: CivilDate) -> Bool {
    switch self {
    case .japan: JapaneseHolidays.contains(day)
    }
  }
}

enum JapaneseHolidays {
  static func contains(_ day: CivilDate) -> Bool {
    isNationalHoliday(day) || isSubstituteHoliday(day) || isBetweenHolidays(day)
  }

  private static func isNationalHoliday(_ date: CivilDate) -> Bool {
    let day = date.day
    func isMonday(_ nth: Int) -> Bool { date.weekday == .monday && (day - 1) / 7 + 1 == nth }
    switch date.month {
    case 1: return day == 1 || isMonday(2)
    case 2: return day == 11 || day == 23
    case 3: return day == equinoxDay(date.year, base: 20.8431)
    case 4: return day == 29
    case 5: return (3...5).contains(day)
    case 7: return isMonday(3)
    case 8: return day == 11
    case 9: return isMonday(3) || day == equinoxDay(date.year, base: 23.2488)
    case 10: return isMonday(2)
    case 11: return day == 3 || day == 23
    default: return false
    }
  }

  private static func equinoxDay(_ year: Int, base: Double) -> Int {
    let elapsed = year - 1980
    return Int(base + 0.242194 * Double(elapsed)) - elapsed / 4
  }

  private static func isSubstituteHoliday(_ day: CivilDate) -> Bool {
    guard !isNationalHoliday(day) else { return false }
    var previous = day.advanced(by: -1)
    while isNationalHoliday(previous) {
      if previous.weekday == .sunday { return true }
      previous = previous.advanced(by: -1)
    }
    return false
  }

  private static func isBetweenHolidays(_ day: CivilDate) -> Bool {
    !isNationalHoliday(day) && isNationalHoliday(day.advanced(by: -1))
      && isNationalHoliday(day.advanced(by: 1))
  }
}
