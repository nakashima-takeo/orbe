import Foundation

public struct JobDefinitionIssue: Hashable, Sendable {
  public let place: String
  public let reason: String

  public init(place: String, reason: String) {
    self.place = place
    self.reason = reason
  }

  public var message: String { place.isEmpty ? reason : "\(place): \(reason)" }

  public func inside(_ outer: String) -> JobDefinitionIssue {
    let separator = place.isEmpty || place.hasPrefix("[") ? "" : "."
    return JobDefinitionIssue(place: outer + separator + place, reason: reason)
  }
}

public struct JobDefinitionError: Error, Equatable, Sendable {
  public let issues: [JobDefinitionIssue]

  public init(issues: [JobDefinitionIssue]) { self.issues = issues }

  public var message: String { issues.map(\.message).joined(separator: "\n") }
}

final class IssueLog {
  private(set) var issues: [JobDefinitionIssue] = []
  private var reported: Set<JobDefinitionIssue> = []

  func report(_ place: String, _ reason: String) {
    let issue = JobDefinitionIssue(place: place, reason: reason)
    if reported.insert(issue).inserted { issues.append(issue) }
  }

  func throwIfAny() throws(JobDefinitionError) {
    if !issues.isEmpty { throw JobDefinitionError(issues: issues) }
  }
}

extension JSONValue {
  init(definition json: Data) throws(JobDefinitionError) {
    do { try self.init(json: json) } catch { throw JobDefinitionError(error) }
  }
}

extension JobDefinitionError {
  fileprivate init(_ error: JSONReadError) {
    self.init(issues: [JobDefinitionIssue(place: "", reason: error.reason)])
  }
}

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

  func text() -> String? {
    guard let text = nonEmpty()?.string() else { return nil }
    guard !JobTemplate.isEmbedded(in: text) else { return fail("{{...}} is not expanded here") }
    return text
  }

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

extension CivilDate {
  init?(text: some StringProtocol) {
    guard let match = String(text).wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})/),
      let year = Int(match.1), let month = Int(match.2), let day = Int(match.3)
    else { return nil }
    self.init(year: year, month: month, day: day)
  }
}

extension TimeOfDay {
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

  public init?(offsetDateTime text: String) {
    let form = /([0-9-]{10})T([0-9:]{5}):[0-5][0-9](?:Z|[+-][0-9]{2}:?[0-5][0-9])/
    guard let match = text.wholeMatch(of: form), CivilDate(text: match.1) != nil,
      TimeOfDay(text: match.2) != nil, let instant = try? Date(text, strategy: .iso8601)
    else { return nil }
    self = instant
  }
}
