import Foundation
import OrbeJobCore

indirect enum ControlParamType: Equatable {
  case int
  case bool
  case string
  case strings
  case objects
  case workspaceId
  case runId
  case dateTime
  case absolutePath
  case any
  case json
  case jsonObject
  case clearable(ControlParamType)
}

enum ClearableValue<Value> {
  case set(Value)
  case clear
}

struct ControlParams {
  let fromJob: Bool
  private let values: [String: Any]
  private let types: [String: ControlParamType]
  private let jsonValues: [String: JSONValue]
  private let prefix: String

  init(
    _ values: [String: Any], accepting types: [String: ControlParamType],
    jsonValues: [String: JSONValue] = [:], prefix: String = "", fromJob: Bool = false
  ) throws(ControlError) {
    if let unknown = values.keys.sorted().first(where: { types[$0] == nil }) {
      throw ControlError(code: -32602, message: "unknown \(prefix)\(unknown)")
    }
    self.fromJob = fromJob
    self.values = values
    self.types = types
    self.jsonValues = jsonValues
    self.prefix = prefix
  }

  private static let fromJobKey = "fromJob"
  private static let envelopeKeys: Set = ["jsonrpc", "id", "method", "params", fromJobKey]

  init(
    request: [String: Any], line: Data, accepting types: [String: ControlParamType]
  ) throws(ControlError) {
    if let unknown = request.keys.sorted().first(where: { !Self.envelopeKeys.contains($0) }) {
      throw ControlError(code: -32602, message: "unknown \(unknown)")
    }
    guard let fromJob = request[Self.fromJobKey].map(Self.asBool) ?? false else {
      throw ControlError(code: -32602, message: "invalid \(Self.fromJobKey)")
    }
    let values: [String: Any]
    switch request["params"] {
    case nil: values = [:]
    case let object as [String: Any]: values = object
    default: throw ControlError(code: -32602, message: "invalid params")
    }
    let readsJSON = types.values.contains { $0 == .json || $0 == .jsonObject }
    let jsonValues = readsJSON ? try Self.jsonValues(line) : [:]
    try self.init(values, accepting: types, jsonValues: jsonValues, fromJob: fromJob)
  }

  private static func jsonValues(_ line: Data) throws(ControlError) -> [String: JSONValue] {
    let request: JSONValue
    do { request = try JSONValue(json: line, outerNest: JSONValue.messageNest) } catch {
      throw ControlError(code: -32602, message: "invalid params: \(error.reason)")
    }
    guard case .object(let envelope) = request, case .object(let params)? = envelope["params"]
    else { return [:] }
    return params
  }

  func decoded<Request: Decodable>(_ type: Request.Type) throws(ControlError) -> Request {
    // JSONSerialization は、無限大の数を渡すと、捕まえられない例外で異常終了する。
    guard JSONSerialization.isValidJSONObject(values) else { throw invalid("params") }
    do {
      return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: values))
    } catch DecodingError.keyNotFound(let key, _) {
      throw missing(key.stringValue)
    } catch DecodingError.typeMismatch(_, let context),
      DecodingError.valueNotFound(_, let context), DecodingError.dataCorrupted(let context)
    {
      throw invalid(context.codingPath.first?.stringValue ?? "params")
    } catch {
      throw invalid("params")
    }
  }

  func missing(_ key: String) -> ControlError {
    ControlError(code: -32602, message: "missing \(prefix)\(key)")
  }

  func invalid(_ key: String, _ guidance: String? = nil) -> ControlError {
    let place = "\(prefix)\(key)"
    return ControlError(
      code: -32602, message: guidance.map { "invalid \(place): \($0)" } ?? "invalid \(place)")
  }

  func int(_ key: String) throws(ControlError) -> Int { try required(key, optionalInt(key)) }
  func optionalInt(_ key: String) throws(ControlError) -> Int? { try read(key, .int, Self.asInt) }
  func optionalInt(
    _ key: String, in range: ClosedRange<Int>
  ) throws(ControlError) -> Int? {
    guard let value = try optionalInt(key) else { return nil }
    guard range.contains(value) else {
      throw invalid(key, "pass \(range.lowerBound) to \(range.upperBound)")
    }
    return value
  }

  func int(_ key: String, within limit: IntLimit) throws(ControlError) -> Int {
    try optionalInt(key, in: limit.range) ?? limit.defaultValue
  }

  func optionalBool(_ key: String) throws(ControlError) -> Bool? {
    try read(key, .bool, Self.asBool)
  }
  func clearableBool(_ key: String) throws(ControlError) -> ClearableValue<Bool>? {
    try clearable(key, .bool, Self.asBool)
  }

  func string(_ key: String) throws(ControlError) -> String {
    try required(key, optionalString(key))
  }
  func optionalString(_ key: String) throws(ControlError) -> String? {
    try read(key, .string) { $0 as? String }
  }

  func clearableString(_ key: String) throws(ControlError) -> ClearableValue<String>? {
    try clearable(key, .string) { $0 as? String }
  }

  func strings(_ key: String) throws(ControlError) -> [String] {
    try required(key, optionalStrings(key))
  }
  func optionalStrings(_ key: String) throws(ControlError) -> [String]? {
    try read(key, .strings) { $0 as? [String] }
  }

  func optionalObjects(_ key: String) throws(ControlError) -> [[String: Any]]? {
    try read(key, .objects) { $0 as? [[String: Any]] }
  }

  func clearableObjects(_ key: String) throws(ControlError) -> ClearableValue<[[String: Any]]>? {
    try clearable(key, .objects) { $0 as? [[String: Any]] }
  }

  func value(_ key: String) throws(ControlError) -> Any {
    try required(key, read(key, .any) { $0 })
  }

  func optionalJson(_ key: String) -> JSONValue? {
    assert(types[key] == .json, "\(prefix)\(key) is not a json argument here")
    return jsonValues[key]
  }

  func jsonObject(_ key: String) throws(ControlError) -> [String: JSONValue] {
    try required(key, optionalJsonObject(key))
  }
  func optionalJsonObject(_ key: String) throws(ControlError) -> [String: JSONValue]? {
    assert(types[key] == .jsonObject, "\(prefix)\(key) is not a json object argument here")
    guard let value = jsonValues[key] else { return nil }
    guard case .object(let fields) = value else { throw invalid(key, "must be an object") }
    return fields
  }

  private static let workspaceKey = "workspaceId"

  func workspaceId() throws(ControlError) -> UUID {
    try required(Self.workspaceKey, optionalWorkspaceId())
  }
  func optionalWorkspaceId() throws(ControlError) -> UUID? {
    try read(Self.workspaceKey, .workspaceId, Self.asUUID)
  }

  func runId() throws(ControlError) -> UUID {
    try required("runId", read("runId", .runId, Self.asUUID))
  }

  func dateTime(_ key: String) throws(ControlError) -> Date {
    let text = try required(key, read(key, .dateTime) { $0 as? String })
    guard let date = Date(offsetDateTime: text) else {
      throw invalid(key, Date.offsetDateTimeRule)
    }
    return date
  }

  func absolutePath(_ key: String) throws(ControlError) -> String {
    try required(key, optionalAbsolutePath(key))
  }
  func optionalAbsolutePath(_ key: String) throws(ControlError) -> String? {
    guard let path = try read(key, .absolutePath, { $0 as? String }) else { return nil }
    guard Self.isAbsolutePath(path) else { throw invalid(key, "must be an absolute path") }
    return path
  }

  private static func isAbsolutePath(_ text: String) -> Bool {
    text.utf8.first == 0x2F
      && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  private func required<T>(_ key: String, _ value: T?) throws(ControlError) -> T {
    guard let value else { throw missing(key) }
    return value
  }

  private func read<T>(_ key: String, _ type: ControlParamType, _ cast: (Any) -> T?)
    throws(ControlError) -> T?
  {
    assert(types[key] == type, "\(prefix)\(key) is not a \(type) argument here")
    guard let raw = values[key] else { return nil }
    guard let value = cast(raw) else { throw invalid(key) }
    return value
  }

  private func clearable<T>(_ key: String, _ type: ControlParamType, _ cast: (Any) -> T?)
    throws(ControlError) -> ClearableValue<T>?
  {
    assert(types[key] == .clearable(type), "\(prefix)\(key) is not a clearable \(type) here")
    guard let raw = values[key] else { return nil }
    if raw is NSNull { return .clear }
    guard let value = cast(raw) else { throw invalid(key) }
    return .set(value)
  }

  private static func isBool(_ raw: Any) -> Bool {
    (raw as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
  }

  private static func asInt(_ raw: Any) -> Int? { isBool(raw) ? nil : raw as? Int }

  private static func asBool(_ raw: Any) -> Bool? { isBool(raw) ? raw as? Bool : nil }

  private static func asUUID(_ raw: Any) -> UUID? {
    (raw as? String).flatMap(UUID.init(uuidString:))
  }
}
