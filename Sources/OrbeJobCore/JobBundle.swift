import Foundation

public struct JobBundle: Equatable, Sendable {
  public struct Job: Equatable, Sendable {
    public let isEnabled: Bool
    public let definition: JobDefinition
    public let place: String

    fileprivate static func read(_ fields: FieldReader) -> Job? {
      let isEnabled = fields.optional("enabled")?.boolean() ?? true
      let cursor = fields.required("definition")
      guard let cursor, let definition = cursor.definition(JobDefinition.init(_:)) else {
        return nil
      }
      return Job(isEnabled: isEnabled, definition: definition, place: cursor.place)
    }
  }

  public let calendars: [JobCalendarDefinition]
  public let resources: [JobResource]
  public let jobs: [Job]

  static let nest = 3
}

extension JobBundle {
  public init(_ document: JSONValue) throws(JobDefinitionError) {
    self = try readDocument(document, outerNest: Self.nest) { fields, _ in
      let calendars = Self.items(fields.optional("calendars"), "id", \.id) {
        $0.definition(JobCalendarDefinition.init(_:))
      }
      let resources = Self.items(fields.optional("resources"), "name", \.name) {
        $0.object(JobResource.read)
      }
      let jobs = Self.items(fields.required("jobs"), "definition.id", \.definition.id) {
        $0.object(Job.read)
      }
      return JobBundle(calendars: calendars, resources: resources, jobs: jobs)
    }
  }

  private static func items<T>(
    _ list: JSONCursor?, _ field: String, _ id: (T) -> String, _ read: (JSONCursor) -> T?
  ) -> [T] {
    var seen: Set<String> = []
    return (list?.elements() ?? []).compactMap { cursor in
      guard let item = read(cursor) else { return nil }
      if !seen.insert(id(item)).inserted {
        cursor.log.report("\(cursor.place).\(field)", "duplicate \"\(id(item))\"")
      }
      return item
    }
  }

  public static func document(
    calendars: [JSONValue], resources: [(name: String, capacity: Int)],
    jobs: [(isEnabled: Bool, definition: JSONValue)]
  ) -> JSONValue {
    .object([
      "calendars": .array(calendars),
      "resources": .array(
        resources.map {
          .object(["name": .string($0.name), "capacity": .number(Decimal($0.capacity))])
        }),
      "jobs": .array(
        jobs.map { .object(["enabled": .bool($0.isEnabled), "definition": $0.definition]) }),
    ])
  }
}
