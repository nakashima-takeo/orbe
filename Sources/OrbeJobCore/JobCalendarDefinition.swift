import Foundation

public struct JobCalendarDefinition: Equatable, Sendable {
  public let id: String
  public let name: String?
  public let calendar: JobCalendar
  private let document: JSONValue
}

extension JobCalendarDefinition {
  public init(json: Data) throws(JobDefinitionError) { try self.init(JSONValue(definition: json)) }

  public init(_ document: JSONValue) throws(JobDefinitionError) {
    self = try readDocument(document, Self.read)
  }

  public var json: Data { Data(document.compactText.utf8) }

  private static func read(_ fields: FieldReader, document: JSONValue) -> JobCalendarDefinition? {
    let id = fields.required("id")?.identifier()
    let name = fields.optional("name")?.text()
    let calendar = JobCalendar(
      closedWeekdays: fields.optional("closedWeekdays")?.set { $0.weekday() } ?? [],
      nationalHolidays: fields.optional("nationalHolidays")?.choice(),
      overrides: overrides(fields),
      dayBoundary: fields.optional("dayBoundary")?.timeOfDay() ?? .midnight,
      timeZone: fields.optional("timeZone")?.timeZone())
    return id.map {
      JobCalendarDefinition(id: $0, name: name, calendar: calendar, document: document)
    }
  }

  private static func overrides(_ fields: FieldReader) -> [CivilDate: JobCalendar.DayKind] {
    let businessDays = fields.optional("businessDays")?.set { $0.civilDate() } ?? []
    let closedDays =
      fields.optional("closedDays")?.set { cursor -> CivilDate? in
        let day = cursor.civilDate()
        if let day, businessDays.contains(day) { return cursor.fail("is also in businessDays") }
        return day
      } ?? []
    return Dictionary(
      uniqueKeysWithValues: businessDays.map { ($0, .business) } + closedDays.map { ($0, .closed) })
  }
}

extension JSONCursor {
  fileprivate func timeZone() -> TimeZone? {
    guard let text = string() else { return nil }
    guard text.contains("/") || ["UTC", "GMT"].contains(text), let zone = TimeZone(identifier: text)
    else { return fail("unknown time zone \"\(text)\" (use a name such as Asia/Tokyo, or UTC)") }
    return zone
  }
}
