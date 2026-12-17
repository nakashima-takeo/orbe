import CoreFoundation
import Foundation

/// `JSONSerialization` の `Bool` と `0`/`1` の混同を防ぐための厳密な JSON 値型。
enum HarnessJSONValue: Equatable, Sendable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([HarnessJSONValue])
  case object([String: HarnessJSONValue])

  static func parse(line: Data) -> HarnessJSONValue? {
    guard let raw = try? JSONSerialization.jsonObject(with: line) else { return nil }
    return fromFoundation(raw)
  }

  static func fromFoundation(_ raw: Any) -> HarnessJSONValue {
    if raw is NSNull { return .null }
    if let string = raw as? String { return .string(string) }
    if let number = raw as? NSNumber {
      if CFGetTypeID(number) == CFBooleanGetTypeID() {
        return .bool(number.boolValue)
      }
      if !CFNumberIsFloatType(number) {
        var value: Int64 = 0
        if CFNumberGetValue(number, .sInt64Type, &value) {
          return .int(value)
        }
      }
      let doubleValue = number.doubleValue
      return doubleValue.isFinite ? .double(doubleValue) : .null
    }
    if let array = raw as? [Any] { return .array(array.map(fromFoundation)) }
    if let dict = raw as? [String: Any] { return .object(dict.mapValues(fromFoundation)) }
    return .null
  }

  func toFoundation() -> Any {
    switch self {
    case .null: NSNull()
    case .bool(let value): NSNumber(value: value)
    case .int(let value): NSNumber(value: value)
    case .double(let value): NSNumber(value: value)
    case .string(let value): value
    case .array(let values): values.map { $0.toFoundation() }
    case .object(let dict): dict.mapValues { $0.toFoundation() }
    }
  }

  func encodeNDJSON() -> Data? {
    switch self {
    case .object, .array:
      guard var data = try? JSONSerialization.data(withJSONObject: toFoundation()) else {
        return nil
      }
      data.append(0x0A)
      return data
    default:
      return nil
    }
  }

  var isNull: Bool {
    if case .null = self { return true }
    return false
  }

  var boolValue: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  var intValue: Int64? {
    if case .int(let value) = self { return value }
    return nil
  }

  /// `.int` と有限の `.double` を `Double` として読む（`.bool` は `nil`）。
  var numberValue: Double? {
    switch self {
    case .int(let value): Double(value)
    case .double(let value): value.isFinite ? value : nil
    default: nil
    }
  }

  var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  var arrayValue: [HarnessJSONValue]? {
    if case .array(let value) = self { return value }
    return nil
  }

  var objectValue: [String: HarnessJSONValue]? {
    if case .object(let value) = self { return value }
    return nil
  }

  subscript(_ key: String) -> HarnessJSONValue? {
    objectValue?[key]
  }
}

enum HarnessJSONRPCID: Hashable, Sendable {
  case int(Int64)
  case string(String)

  init?(_ value: HarnessJSONValue?) {
    switch value {
    case .int(let id): self = .int(id)
    case .string(let id): self = .string(id)
    default: return nil
    }
  }

  var jsonValue: HarnessJSONValue {
    switch self {
    case .int(let id): .int(id)
    case .string(let id): .string(id)
    }
  }
}
