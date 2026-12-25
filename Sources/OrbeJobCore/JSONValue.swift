import Foundation

/// JSON の値。数は 10 進で持つ（`Double` では、外部サービスの ID のような大きな整数の桁が落ちる）。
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

/// `JSONDecoder` に読ませる形。`JSONValue` を `Decodable` にすると、深さを調べない読み方が、どこからでもできるようになる。
private struct DecodedValue: Decodable {
  let value: JSONValue

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    /// 種類が違えば nil。種類は合うのに読めない値の誤りは、そのまま投げる。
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

/// JSON の数を `Decimal` にできない。
private struct UnreadableNumber: Error {}

/// JSON を読めない理由。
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
  /// 配列とオブジェクトの入れ子の上限。読むときも書き出すときも、1 段ごとに呼び出しが重なり、深い値では、メイン以外のスレッドの
  /// スタックがあふれる。
  static let longestNest = 64

  /// 制御 API の要求と応答が、値の外側に加える入れ子の段数の上限。書き出し（`JobBundle`）に入れた定義が、いちばん深い
  /// （`{"params":{"bundle":…}}`）。
  public static let messageNest = 2 + JobBundle.nest

  /// 外から届いた JSON を読む。`JSONDecoder` には、512 段を超える入れ子で異常終了する入力があるので、先に深さを調べる。
  /// `outerNest` は、値を包む封筒の段数。その分だけ、入れ子の上限を増やす。
  public init(json: Data, outerNest: Int = 0) throws(JSONReadError) {
    // UTF-16 と UTF-32 の JSON は、必ず 0 のバイトを含む。`JSONDecoder` はどちらも読むので、除かないと、次の走査と読み方がずれる。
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
      // `01` のような書き誤りも、範囲外の数と同じ誤りで届く。
      throw error is UnreadableNumber && Self.hasOnlyWellFormedNumbers(structure)
        ? .numberOutOfRange : .malformed
    }
  }

  /// 文字列を除いた残り。入れ子の括弧と数は、ここにだけある。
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

  /// 配列とオブジェクトの入れ子が、`levels` 段に収まるか。
  func fits(_ levels: Int = longestNest) -> Bool {
    switch self {
    case .null, .bool, .number, .string: true
    case .array(let items): levels > 0 && items.allSatisfy { $0.fits(levels - 1) }
    case .object(let fields): levels > 0 && fields.values.allSatisfy { $0.fits(levels - 1) }
    }
  }

  /// 入れ子が上限を超え、保存しても読み戻せない。
  public var isNestedTooDeep: Bool { !fits() }

  public subscript(_ key: String) -> JSONValue? {
    if case .object(let fields) = self { fields[key] } else { nil }
  }

  /// 1 行の JSON。
  public var compactText: String { text(formatted: []) }

  public var indentedText: String { text(formatted: .prettyPrinted) }

  private func text(formatted format: JSONEncoder.OutputFormatting) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = format.union([.sortedKeys, .withoutEscapingSlashes])
    guard let data = try? encoder.encode(self), let text = String(bytes: data, encoding: .utf8)
    else { preconditionFailure("JSON にできない値は無い") }
    return text
  }

  /// 文字列へ埋め込む形。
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
