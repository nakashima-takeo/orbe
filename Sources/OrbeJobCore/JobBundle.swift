import Foundation

/// 1 つのワークスペースのジョブと、それらが使うカレンダーとリソースの、書き出し。ワークスペースと版は含まない。
public struct JobBundle: Equatable, Sendable {
  public struct Job: Equatable, Sendable {
    public let isEnabled: Bool
    public let definition: JobDefinition
    /// 書き出しの JSON の中の、定義の場所。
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

  /// 書き出しの JSON が、定義の外側に加える入れ子の段数（`{"jobs":[{"definition":…}]}`）。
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

  /// 読めた要素。`field` は、重複を調べる `id` を書いた項目。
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

  /// 書き出しの JSON。読めない定義も書き出せるように、定義は保存した JSON のまま受け取る。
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
