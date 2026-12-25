import Foundation

public enum JSONValue: Hashable, Sendable {
  case null
  case bool(Bool)
  case number(Decimal)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])
}

extension JSONValue: Encodable {
  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }
}

private struct DecodedValue: Decodable {
  let value: JSONValue

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    func decode<T: Decodable>(_ type: T.Type) throws -> T? {
      do { return try container.decode(type) } catch DecodingError.typeMismatch { return nil }
    }
    func decodeNumber() throws -> Decimal? {
      do { return try decode(Decimal.self) } catch { throw UnreadableNumber() }
    }
    if container.decodeNil() {
      value = .null
    } else if let flag = try decode(Bool.self) {
      value = .bool(flag)
    } else if let number = try decodeNumber() {
      value = .number(number)
    } else if let text = try decode(String.self) {
      value = .string(text)
    } else if let items = try decode([DecodedValue].self) {
      value = .array(items.map(\.value))
    } else {
      value = .object(try container.decode([String: DecodedValue].self).mapValues(\.value))
    }
  }
}

private struct UnreadableNumber: Error {}

public enum JSONReadError: Error {
  case malformed, nestedTooDeep, numberOutOfRange

  public var reason: String {
    switch self {
    case .malformed: "not valid JSON in UTF-8"
    case .nestedTooDeep: "nested more than \(JSONValue.longestNest) levels"
    case .numberOutOfRange: "has a number out of range (about 1e-128 to 1e127)"
    }
  }
}

extension JSONValue {
  static let longestNest = 64

  public static let messageNest = 2 + JobBundle.nest

  public init(json: Data, outerNest: Int = 0) throws(JSONReadError) {
    guard !json.contains(0) else { throw .malformed }
    let structure = Self.outsideStrings(json)
    var nest = 0
    for byte in structure {
      switch byte {
      case UInt8(ascii: "["), UInt8(ascii: "{"): nest += 1
      case UInt8(ascii: "]"), UInt8(ascii: "}"): nest -= 1
      default: break
      }
      guard nest <= Self.longestNest + outerNest else { throw .nestedTooDeep }
    }
    do { self = try JSONDecoder().decode(DecodedValue.self, from: json).value } catch {
      throw error is UnreadableNumber && Self.hasOnlyWellFormedNumbers(structure)
        ? .numberOutOfRange : .malformed
    }
  }

  private static func outsideStrings(_ json: Data) -> [UInt8] {
    var rest: [UInt8] = []
    var isInString = false
    var isEscaped = false
    for byte in json {
      if isEscaped {
        isEscaped = false
      } else if byte == UInt8(ascii: "\"") {
        isInString.toggle()
      } else if isInString {
        isEscaped = byte == UInt8(ascii: "\\")
      } else {
        rest.append(byte)
      }
    }
    return rest
  }

  private static func hasOnlyWellFormedNumbers(_ structure: [UInt8]) -> Bool {
    let form = /-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?/
    guard let text = String(bytes: structure, encoding: .utf8) else { return false }
    return text.matches(of: /[-0-9][-+.0-9eE]*/).allSatisfy {
      $0.output.wholeMatch(of: form) != nil
    }
  }

  func fits(_ levels: Int = longestNest) -> Bool {
    switch self {
    case .null, .bool, .number, .string: true
    case .array(let items): levels > 0 && items.allSatisfy { $0.fits(levels - 1) }
    case .object(let fields): levels > 0 && fields.values.allSatisfy { $0.fits(levels - 1) }
    }
  }

  public var isNestedTooDeep: Bool { !fits() }

  public subscript(_ key: String) -> JSONValue? {
    if case .object(let fields) = self { fields[key] } else { nil }
  }

  public var compactText: String { text(formatted: []) }

  public var indentedText: String { text(formatted: .prettyPrinted) }

  private func text(formatted format: JSONEncoder.OutputFormatting) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = format.union([.sortedKeys, .withoutEscapingSlashes])
    guard let data = try? encoder.encode(self), let text = String(bytes: data, encoding: .utf8)
    else { preconditionFailure("JSON にできない値は無い") }
    return text
  }

  var embeddedText: String {
    if case .string(let text) = self { return text }
    return compactText
  }

  enum Kind: String {
    case null, boolean, number, string, array, object
  }

  var kind: Kind {
    switch self {
    case .null: .null
    case .bool: .boolean
    case .number: .number
    case .string: .string
    case .array: .array
    case .object: .object
    }
  }
}
