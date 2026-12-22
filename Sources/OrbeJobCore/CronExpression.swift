import Foundation

/// 5 欄（分 時 日 月 曜日）の cron 式。解析に成功しないと作れない。作れた式は必ずいつか一致し、日と曜日の少なくとも一方は
/// `*`。だから 5 欄はすべて「かつ」で照合できる（標準の cron で「どちらか一致」になる式は受け付けない）。
public struct CronExpression: Equatable, Sendable {
  /// 受け取った式（前後の空白を除く）。
  public let expression: String
  let minutes: Set<Int>
  let hours: Set<Int>
  let days: Set<Int>
  let months: Set<Int>
  let weekdays: Set<Weekday>

  public init(_ text: String) throws(CronError) {
    expression = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let fields = expression.split(whereSeparator: \.isWhitespace).map(String.init)
    guard fields.count == 5 else { throw .fieldCount }
    minutes = try Self.parse(fields[0], .minute)
    hours = try Self.parse(fields[1], .hour)
    days = try Self.parse(fields[2], .day)
    months = try Self.parse(fields[3], .month)
    let weekdayNumbers = try Self.parse(fields[4], .weekday)
    weekdays = Set(weekdayNumbers.map { Weekday.allCases[$0 % 7] })
    // 標準の cron は「絞ったか」を値でなく書き方で決める（`1-31` も絞ったことになる）。
    guard fields[2] == "*" || fields[4] == "*" else { throw .dayAndWeekday }
    guard days.contains(where: { day in months.contains { day <= Self.longestMonth[$0 - 1] } })
    else { throw .neverMatches }
  }

  /// 2 月は 29 日（閏年に来る）。
  private static let longestMonth = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]

  public enum Field: Sendable {
    case minute, hour, day, month, weekday

    var range: ClosedRange<Int> {
      switch self {
      case .minute: 0...59
      case .hour: 0...23
      case .day: 1...31
      case .month: 1...12
      case .weekday: 0...7
      }
    }

    var names: [String] {
      switch self {
      case .month:
        ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
      case .weekday: ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
      case .minute, .hour, .day: []
      }
    }
  }

  private static func parse(_ text: String, _ field: Field) throws(CronError) -> Set<Int> {
    var values = Set<Int>()
    for item in text.split(separator: ",", omittingEmptySubsequences: false) {
      guard let part = parseItem(item, field) else { throw .invalidField(field, text) }
      values.formUnion(part)
    }
    return values
  }

  /// `*`・`a`・`a-b` と、それに刻み `/n` を付けたもの。`a/n` は a から欄の最大まで。
  private static func parseItem(_ item: Substring, _ field: Field) -> Set<Int>? {
    let pieces = item.split(separator: "/", omittingEmptySubsequences: false)
    guard (1...2).contains(pieces.count) else { return nil }
    var step = 1
    if pieces.count == 2 {
      guard let n = number(pieces[1]), n > 0 else { return nil }
      step = n
    }
    let lower: Int
    let upper: Int
    if pieces[0] == "*" {
      (lower, upper) = (field.range.lowerBound, field.range.upperBound)
    } else {
      let bounds = pieces[0].split(separator: "-", omittingEmptySubsequences: false)
      guard (1...2).contains(bounds.count),
        let first = value(bounds[0], field),
        let last = bounds.count == 2 ? value(bounds[1], field) : first
      else { return nil }
      (lower, upper) = (
        first, bounds.count == 1 && pieces.count == 2 ? field.range.upperBound : last
      )
    }
    guard lower <= upper else { return nil }
    return Set(stride(from: lower, through: upper, by: step))
  }

  private static func value(_ text: Substring, _ field: Field) -> Int? {
    let named = field.names.firstIndex(of: text.lowercased()).map { $0 + field.range.lowerBound }
    guard let value = named ?? number(text), field.range.contains(value) else { return nil }
    return value
  }

  private static func number(_ text: Substring) -> Int? {
    guard !text.isEmpty, text.count <= 4, text.allSatisfy({ $0.isASCII && $0.isNumber }) else {
      return nil
    }
    return Int(text)
  }
}

public enum CronError: Error, Equatable, Sendable {
  case fieldCount
  /// 範囲外・逆順の範囲・刻み 0・解釈できない文字。値は欄に書かれた文字列。
  case invalidField(CronExpression.Field, String)
  /// 日と曜日の両方が `*` 以外。
  case dayAndWeekday
  case neverMatches
}
