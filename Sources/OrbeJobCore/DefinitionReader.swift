import Foundation

/// 定義の誤り 1 件。
public struct JobDefinitionIssue: Hashable, Sendable {
  /// JSON の中の場所（`steps[2].when`）。定義全体なら空。
  public let place: String
  public let reason: String

  public init(place: String, reason: String) {
    self.place = place
    self.reason = reason
  }

  public var message: String { place.isEmpty ? reason : "\(place): \(reason)" }

  /// 定義を `outer` に置いた JSON の中での誤り。
  public func inside(_ outer: String) -> JobDefinitionIssue {
    let separator = place.isEmpty || place.hasPrefix("[") ? "" : "."
    return JobDefinitionIssue(place: outer + separator + place, reason: reason)
  }
}

public struct JobDefinitionError: Error, Equatable, Sendable {
  /// 1 件以上。
  public let issues: [JobDefinitionIssue]

  public init(issues: [JobDefinitionIssue]) { self.issues = issues }

  public var message: String { issues.map(\.message).joined(separator: "\n") }
}

/// 見つけた誤りの記録。最初の誤りで止めずに読み進め、直す箇所を一度にすべて返すために使う。
final class IssueLog {
  private(set) var issues: [JobDefinitionIssue] = []
  private var reported: Set<JobDefinitionIssue> = []

  /// 同じ場所の同じ誤りは、1 件にまとめる。
  func report(_ place: String, _ reason: String) {
    let issue = JobDefinitionIssue(place: place, reason: reason)
    if reported.insert(issue).inserted { issues.append(issue) }
  }

  func throwIfAny() throws(JobDefinitionError) {
    if !issues.isEmpty { throw JobDefinitionError(issues: issues) }
  }
}

extension JSONValue {
  /// 定義の JSON を読む。
  init(definition json: Data) throws(JobDefinitionError) {
    do { try self.init(json: json) } catch { throw JobDefinitionError(error) }
  }
}

extension JobDefinitionError {
  fileprivate init(_ error: JSONReadError) {
    self.init(issues: [JobDefinitionIssue(place: "", reason: error.reason)])
  }
}

/// 定義の値を読む。`read` には、最上位の項目と、値の全体を渡す。`outerNest` は、`document` が定義を包む入れ子の段数。
func readDocument<T>(
  _ document: JSONValue, outerNest: Int = 0, _ read: (FieldReader, JSONValue) -> T?
) throws(JobDefinitionError) -> T {
  guard document.fits(JSONValue.longestNest + outerNest) else {
    throw JobDefinitionError(.nestedTooDeep)
  }
  let log = IssueLog()
  let result = JSONCursor(value: document, place: "", log: log).object { read($0, document) }
  try log.throwIfAny()
  guard let result else { preconditionFailure("読めない値は、必ず誤りとして記録される") }
  return result
}

/// JSON の値 1 つと、その場所。読めない値は、誤りを `log` に記録して nil を返す。
struct JSONCursor {
  let value: JSONValue
  let place: String
  let log: IssueLog

  func fail<T>(_ reason: String) -> T? {
    log.report(place, reason)
    return nil
  }

  private func mismatch<T>(_ expected: String) -> T? {
    fail("expected \(expected), got \(value.kind.rawValue)")
  }

  /// 空の配列と、空白だけの文字列を受け付けない。
  func nonEmpty() -> JSONCursor? {
    switch value {
    case .array(let items) where items.isEmpty: fail("must not be empty")
    case .string(let text) where text.allSatisfy(\.isWhitespace): fail("must not be empty")
    default: self
    }
  }

  func string() -> String? {
    guard case .string(let text) = value else { return mismatch("a string") }
    return text
  }

  /// `{{...}}` を展開しない文字列。展開されるという誤解に気づけるよう、`{{` を含むものは受け付けない。
  func text() -> String? {
    guard let text = nonEmpty()?.string() else { return nil }
    guard !JobTemplate.isEmbedded(in: text) else { return fail("{{...}} is not expanded here") }
    return text
  }

  /// ID と名前。条件式の `steps.<id>` とコマンドの引数に、そのまま書ける綴りだけを受け付ける。
  func identifier() -> String? {
    guard let text = string() else { return nil }
    if let issue = identifierIssue(text) { return fail(issue) }
    return text
  }

  func boolean() -> Bool? {
    guard case .bool(let flag) = value else { return mismatch("true or false") }
    return flag
  }

  func integer(in range: ClosedRange<Int>) -> Int? {
    guard case .number(let number) = value else { return mismatch("an integer") }
    guard let integer = Int(number.description), range.contains(integer) else {
      return fail("must be an integer from \(range.lowerBound) to \(range.upperBound)")
    }
    return integer
  }

  func seconds(from shortest: Int = 1) -> Int? { integer(in: shortest...365 * 24 * 3600) }

  func choice<T: RawRepresentable & CaseIterable>(_ type: T.Type = T.self) -> T?
  where T.RawValue == String {
    guard let text = string() else { return nil }
    return T(rawValue: text) ?? unknown(text, T.allCases.map(\.rawValue))
  }

  func unknown<T>(_ text: String, _ accepted: [String]) -> T? {
    fail("unknown value \"\(text)\" (one of \(accepted.joined(separator: ", ")))")
  }

  func elements() -> [JSONCursor]? {
    guard case .array(let values) = value else { return mismatch("an array") }
    return values.enumerated().map {
      JSONCursor(value: $1, place: "\(place)[\($0)]", log: log)
    }
  }

  /// 重複の無い並び。読めない要素があれば nil。
  func set<T: Hashable>(_ read: (JSONCursor) -> T?) -> Set<T>? {
    guard let elements = elements() else { return nil }
    let items = elements.map(read)
    var result = Set<T>()
    for (element, item) in zip(elements, items) {
      if let item, !result.insert(item).inserted { log.report(element.place, "duplicate") }
    }
    return items.contains { $0 == nil } ? nil : result
  }

  func entries() -> [(key: String, cursor: JSONCursor)]? {
    guard case .object(let fields) = value else { return mismatch("an object") }
    return fields.sorted { $0.key < $1.key }.map {
      ($0.key, JSONCursor(value: $0.value, place: Self.join(place, $0.key), log: log))
    }
  }

  /// 名前を付けたオブジェクトの一覧。
  func table<T>(_ read: (FieldReader) -> T?) -> [String: T]? {
    entries()?.reduce(into: [:]) { result, entry in
      if !isIdentifier(entry.key) {
        log.report(entry.cursor.place, "the name \(identifierRule)")
      }
      result[entry.key] = entry.cursor.object(read)
    }
  }

  func object<T>(_ read: (FieldReader) -> T?) -> T? {
    guard case .object(let fields) = value else { return mismatch("an object") }
    let reader = FieldReader(fields: fields, place: place, log: log)
    let result = read(reader)
    reader.reportUnknown()
    return result
  }

  /// ほかの JSON の中に置いた定義。誤りの場所は、外側の JSON の中の場所にする。
  func definition<T>(_ read: (JSONValue) throws(JobDefinitionError) -> T) -> T? {
    do { return try read(value) } catch {
      for issue in error.issues {
        let moved = issue.inside(place)
        log.report(moved.place, moved.reason)
      }
      return nil
    }
  }

  static func join(_ place: String, _ key: String) -> String {
    guard isIdentifier(key) else { return "\(place)[\(JSONValue.string(key).compactText)]" }
    return place.isEmpty ? key : "\(place).\(key)"
  }
}

/// JSON のオブジェクト 1 つの項目を読む。読もうとした項目を覚えておき、残りを未知の項目として報告する。受け付ける項目の一覧を
/// 別に持つと、読む処理とずれる。
final class FieldReader {
  let place: String
  let log: IssueLog
  private let fields: [String: JSONValue]
  private var accepted: Set<String> = []
  private var knowsAccepted = true

  init(fields: [String: JSONValue], place: String, log: IssueLog) {
    self.fields = fields
    self.place = place
    self.log = log
  }

  func optional(_ key: String) -> JSONCursor? {
    accepted.insert(key)
    return fields[key].map {
      JSONCursor(value: $0, place: JSONCursor.join(place, key), log: log)
    }
  }

  func required(_ key: String) -> JSONCursor? {
    if let cursor = optional(key) { return cursor }
    log.report(JSONCursor.join(place, key), "required")
    return nil
  }

  /// `kind` で決まる読み方をする。`kind` が分からなければ、受け付ける項目も決まらないので、未知の項目を報告しない。
  func kind<T>(_ readers: KeyValuePairs<String, (FieldReader) -> T?>) -> T? {
    guard let cursor = required("kind"), let kind = cursor.string() else {
      knowsAccepted = false
      return nil
    }
    guard let read = readers.first(where: { $0.key == kind })?.value else {
      knowsAccepted = false
      return cursor.unknown(kind, readers.map(\.key))
    }
    return read(self)
  }

  func reportUnknown() {
    guard knowsAccepted else { return }
    for key in fields.keys.sorted() where !accepted.contains(key) {
      log.report(
        JSONCursor.join(place, key),
        "unknown field (accepted: \(accepted.sorted().joined(separator: ", ")))")
    }
  }
}

private let identifierRule = "must be 1-64 letters, digits, _ or - (ASCII), not starting with -"

/// ID に使えなければ、使える文字の説明。
func identifierIssue(_ text: String) -> String? { isIdentifier(text) ? nil : identifierRule }

func isIdentifier(_ text: String) -> Bool {
  (1...64).contains(text.utf8.count) && text.first != "-"
    && text.unicodeScalars.allSatisfy(isNameScalar)
}

func isNameScalar(_ scalar: Unicode.Scalar) -> Bool {
  switch scalar {
  case "a"..."z", "A"..."Z", "0"..."9", "_", "-": true
  default: false
  }
}

// MARK: - 日付と時刻

extension CivilDate {
  /// `YYYY-MM-DD`。
  init?(text: some StringProtocol) {
    guard let match = String(text).wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})/),
      let year = Int(match.1), let month = Int(match.2), let day = Int(match.3)
    else { return nil }
    self.init(year: year, month: month, day: day)
  }
}

extension TimeOfDay {
  /// `HH:MM`。
  init?(text: some StringProtocol) {
    guard let match = String(text).wholeMatch(of: /([0-9]{2}):([0-9]{2})/),
      let hour = Int(match.1), let minute = Int(match.2)
    else { return nil }
    self.init(hour: hour, minute: minute)
  }
}

extension JSONCursor {
  func civilDate() -> CivilDate? {
    guard let text = string() else { return nil }
    return CivilDate(text: text) ?? fail("must be a date such as \"2026-12-29\"")
  }

  func timeOfDay() -> TimeOfDay? {
    guard let text = string() else { return nil }
    return TimeOfDay(text: text) ?? fail("must be a time from 00:00 to 23:59, such as \"09:00\"")
  }

  func weekday() -> Weekday? {
    guard let text = string() else { return nil }
    let names = CronExpression.Field.weekday.names
    return names.firstIndex(of: text).map { Weekday.allCases[$0] } ?? unknown(text, names)
  }

  func instant() -> Date? {
    guard let text = string() else { return nil }
    return Date(offsetDateTime: text) ?? fail(Date.offsetDateTimeRule)
  }
}

extension Date {
  public static let offsetDateTimeRule =
    "must be a date and time with an offset, such as \"2026-12-23T09:00:00+09:00\""

  /// UTC オフセットの付いた ISO 8601 の日時。
  public init?(offsetDateTime text: String) {
    // `Date` の読み取りは、2 月 30 日や 25 時を次の日へ、オフセットの 60 分以上を次の時へ繰り越し、後ろに続く文字を無視する。
    let form = /([0-9-]{10})T([0-9:]{5}):[0-5][0-9](?:Z|[+-][0-9]{2}:?[0-5][0-9])/
    guard let match = text.wholeMatch(of: form), CivilDate(text: match.1) != nil,
      TimeOfDay(text: match.2) != nil, let instant = try? Date(text, strategy: .iso8601)
    else { return nil }
    self = instant
  }
}
