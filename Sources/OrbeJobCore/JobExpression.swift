import Foundation

/// 条件式。構文の検査を通ったものだけが作れる。
public struct JobExpression: Equatable, Sendable {
  let root: Node

  indirect enum Node: Equatable, Sendable {
    case literal(JSONValue)
    case reference(JobReference)
    case list([Node])
    case not(Node)
    /// 2 つずつ入れ子にすると、長い式で再帰が深くなり、スタックがあふれる。
    case and([Node])
    case or([Node])
    case compare(Comparison, Node, Node)
    /// 1 つ目の値が 2 つ目を含む。`in` は左右を入れ替えて持つ。
    case contains(Node, Node)
    case fallback(Node, Node)
  }

  /// 並びは解析で試す順。`<=` より先に `<` を試すと、`=` が残る。
  enum Comparison: String, CaseIterable, Sendable {
    case equal = "=="
    case notEqual = "!="
    case lessOrEqual = "<="
    case greaterOrEqual = ">="
    case less = "<"
    case greater = ">"
  }

  init(_ text: String) throws(ExpressionSyntaxError) {
    var parser = ExpressionParser(text)
    root = try parser.parseCondition()
  }

  /// 条件が成り立つか。
  public func evaluate(_ values: JobValues) throws(ExpressionValueError) -> Bool {
    try root.truth(values)
  }

  var references: [JobReference] { root.references }
}

struct ExpressionSyntaxError: Error, Equatable {
  /// 1 から数えた文字の位置。
  let position: Int
  let reason: String

  var message: String { "\(reason) (at character \(position))" }
}

/// 値を当てはめて初めて分かる誤り。
public struct ExpressionValueError: Error, Equatable, Sendable {
  public let reason: String
}

extension JobExpression.Node {
  var references: [JobReference] {
    switch self {
    case .literal: []
    case .reference(let reference): [reference]
    case .not(let node): node.references
    case .list(let nodes), .and(let nodes), .or(let nodes): nodes.flatMap(\.references)
    case .compare(_, let a, let b), .contains(let a, let b), .fallback(let a, let b):
      a.references + b.references
    }
  }

  /// 値。無ければ誤りにする。無いまま進めると、止めるための条件が成り立ったり、後続がスキップされ続けたりする。
  func present(_ values: JobValues) throws(ExpressionValueError) -> JSONValue {
    if let value = try value(values) { return value }
    let names = references.map(\.text)
    throw ExpressionValueError(
      reason: "\(names.isEmpty ? "null" : names.joined(separator: " ?? ")) is missing "
        + "(compare it with null, or give a value with ??)")
  }

  /// 値。無ければ nil。
  private func value(_ values: JobValues) throws(ExpressionValueError) -> JSONValue? {
    switch self {
    case .literal(let value): return value == .null ? nil : value
    case .reference(let reference): return values.value(reference)
    case .list(let nodes):
      var items: [JSONValue] = []
      for node in nodes { items.append(try node.present(values)) }
      return .array(items)
    case .not(let node): return .bool(!(try node.truth(values)))
    case .and(let nodes):
      for node in nodes where !(try node.truth(values)) { return .bool(false) }
      return .bool(true)
    case .or(let nodes):
      for node in nodes where try node.truth(values) { return .bool(true) }
      return .bool(false)
    case .fallback(let first, let second):
      if let value = try first.value(values) { return value }
      return try second.value(values)
    case .compare(.equal, let a, .literal(.null)), .compare(.equal, .literal(.null), let a):
      return .bool(try a.value(values) == nil)
    case .compare(.notEqual, let a, .literal(.null)), .compare(.notEqual, .literal(.null), let a):
      return .bool(try a.value(values) != nil)
    case .compare(let comparison, let a, let b):
      return .bool(try comparison.holds(a.present(values), b.present(values)))
    case .contains(let whole, let part):
      return .bool(try whole.present(values).contains(part.present(values)))
    }
  }

  fileprivate func truth(_ values: JobValues) throws(ExpressionValueError) -> Bool {
    let value = try present(values)
    guard case .bool(let result) = value else { throw .notCondition(value.kind) }
    return result
  }
}

extension ExpressionValueError {
  static let nestedTooDeep = Self(reason: "the value is \(JSONReadError.nestedTooDeep.reason)")

  static func notCondition(_ kind: JSONValue.Kind) -> Self {
    Self(reason: "expected true or false, got \(kind.rawValue)")
  }

  static func incomparable(
    _ comparison: JobExpression.Comparison, _ a: JSONValue.Kind, _ b: JSONValue.Kind
  ) -> Self {
    Self(reason: "cannot use \(comparison.rawValue) between \(a.rawValue) and \(b.rawValue)")
  }

  static func notSearchable(_ kind: JSONValue.Kind) -> Self {
    Self(reason: "cannot look inside \(kind.rawValue) (in and contains need a string or an array)")
  }

  static func neverContains(_ whole: String, _ part: JSONValue.Kind) -> Self {
    Self(reason: "cannot look for \(part.rawValue) in \(whole)")
  }
}

extension JobExpression.Comparison {
  /// 種類の違う値を「等しくない」とすると、`exitCode == '0'` のような書き誤りが、成り立たない条件として残り続ける。
  func holds(_ a: JSONValue, _ b: JSONValue) throws(ExpressionValueError) -> Bool {
    switch (self, a, b) {
    case (.equal, _, _) where a.kind == b.kind: return a == b
    case (.notEqual, _, _) where a.kind == b.kind: return a != b
    case (.less, .number(let a), .number(let b)): return a < b
    case (.less, .string(let a), .string(let b)): return a < b
    case (.greaterOrEqual, .number, .number), (.greaterOrEqual, .string, .string):
      return !(try Self.less.holds(a, b))
    case (.greater, .number, .number), (.greater, .string, .string):
      return try Self.less.holds(b, a)
    case (.lessOrEqual, .number, .number), (.lessOrEqual, .string, .string):
      return !(try Self.less.holds(b, a))
    default: throw .incomparable(self, a.kind, b.kind)
    }
  }
}

extension JSONValue {
  fileprivate func contains(_ part: JSONValue) throws(ExpressionValueError) -> Bool {
    switch (self, part) {
    case (.string(let text), .string(let piece)):
      // `String` の `contains` は、表示上の 1 文字のまとまりで比べるので、`\r\n` の中の `\n` を見つけない。
      return text.precomposedStringWithCanonicalMapping.utf8
        .contains(piece.precomposedStringWithCanonicalMapping.utf8)
    case (.string, _): throw .neverContains("string", part.kind)
    case (.array(let items), _):
      if items.contains(part) { return true }
      // 一致する要素が無く、種類の違う要素がある並びでは、「含まない」と「書き誤り」を区別できない。
      if let other = items.first(where: { $0 != .null && $0.kind != part.kind }) {
        throw .neverContains("an array that has \(other.kind.rawValue)", part.kind)
      }
      return false
    default: throw .notSearchable(kind)
    }
  }
}

extension JSONCursor {
  func condition() -> JobExpression? {
    guard let text = string() else { return nil }
    do { return try JobExpression(text) } catch { return fail(error.message) }
  }
}
