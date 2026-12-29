import Foundation

public struct JobResource: Equatable, Sendable {
  public let name: String
  public let capacity: Int
}

extension JobResource {
  public init(_ document: JSONValue) throws(JobDefinitionError) {
    self = try readDocument(document) { fields, _ in Self.read(fields) }
  }

  static func read(_ fields: FieldReader) -> JobResource? {
    let name = fields.required("name")?.identifier()
    let capacity = fields.required("capacity")?.integer(in: 1...Int.max)
    guard let name, let capacity else { return nil }
    return JobResource(name: name, capacity: capacity)
  }
}
