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

// MARK: - ありうる値の範囲での評価

/// 式の値として、ありうるもの。
struct PossibleValues {
  /// nil は、どの値もありうる。
  let values: Set<JSONValue>?
  let canBeMissing: Bool

  static let anything = Self(values: nil, canBeMissing: true)

  fileprivate static func flag(canBeTrue: Bool, canBeFalse: Bool) -> Self {
    var values: Set<JSONValue> = []
    if canBeTrue { values.insert(.bool(true)) }
    if canBeFalse { values.insert(.bool(false)) }
    return Self(values: values, canBeMissing: false)
  }

  fileprivate func canBe(_ flag: Bool) -> Bool { values?.contains(.bool(flag)) ?? true }

  fileprivate var canBePresent: Bool { values?.isEmpty != true }
}

extension JobExpression {
  /// 条件が成り立ちうるか。参照どうしの関係は見ないので、実際には成り立たない条件を「成り立ちうる」とすることはあるが、その逆は無い。
  func canBeTrue(_ possible: (JobReference) -> PossibleValues) -> Bool {
    root.possibleValues(possible).canBe(true)
  }
}

extension JobExpression.Node {
  /// `value(_:)` と同じ規則を、ありうる値のすべてに当てはめたもの。評価が誤りになる組み合わせは、値が得られないので含まない。
  fileprivate func possibleValues(
    _ possible: (JobReference) -> PossibleValues
  ) -> PossibleValues {
    switch self {
    case .literal(.null): return PossibleValues(values: [], canBeMissing: true)
    case .literal(let value): return PossibleValues(values: [value], canBeMissing: false)
    case .reference(let reference): return possible(reference)
    case .list: return PossibleValues(values: nil, canBeMissing: false)
    case .not(let node):
      let value = node.possibleValues(possible)
      return .flag(canBeTrue: value.canBe(false), canBeFalse: value.canBe(true))
    case .and(let nodes):
      let (canStop, canFinish) = Self.scan(nodes, until: false, possible)
      return .flag(canBeTrue: canFinish, canBeFalse: canStop)
    case .or(let nodes):
      let (canStop, canFinish) = Self.scan(nodes, until: true, possible)
      return .flag(canBeTrue: canStop, canBeFalse: canFinish)
    case .fallback(let first, let second):
      let first = first.possibleValues(possible)
      guard first.canBeMissing else { return first }
      let second = second.possibleValues(possible)
      return PossibleValues(
        values: first.values.flatMap { values in second.values.map { values.union($0) } },
        canBeMissing: second.canBeMissing)
    case .compare(.equal, let a, .literal(.null)), .compare(.equal, .literal(.null), let a):
      let value = a.possibleValues(possible)
      return .flag(canBeTrue: value.canBeMissing, canBeFalse: value.canBePresent)
    case .compare(.notEqual, let a, .literal(.null)), .compare(.notEqual, .literal(.null), let a):
      let value = a.possibleValues(possible)
      return .flag(canBeTrue: value.canBePresent, canBeFalse: value.canBeMissing)
    case .compare(let comparison, let a, let b):
      return Self.pairs(
        a.possibleValues(possible), b.possibleValues(possible), comparison.holds)
    case .contains(.list(let nodes), let part):
      guard let parts = part.possibleValues(possible).values else {
        return .flag(canBeTrue: true, canBeFalse: true)
      }
      let items = nodes.map { $0.possibleValues(possible).values }
      return .flag(
        canBeTrue: parts.contains { part in items.contains { $0?.contains(part) ?? true } },
        canBeFalse: parts.contains { part in items.allSatisfy { $0 != [part] } })
    case .contains(let whole, let part):
      return Self.pairs(whole.possibleValues(possible), part.possibleValues(possible)) {
        try $0.contains($1)
      }
    }
  }

  /// `&&` と `||` を左から調べる。`stop` になったところで止まりうるかと、最後まで `stop` にならずに進みうるか。
  private static func scan(
    _ nodes: [Self], until stop: Bool, _ possible: (JobReference) -> PossibleValues
  ) -> (canStop: Bool, canFinish: Bool) {
    var canStop = false
    for node in nodes {
      let value = node.possibleValues(possible)
      if value.canBe(stop) { canStop = true }
      if !value.canBe(!stop) { return (canStop, false) }
    }
    return (canStop, true)
  }

  private static func pairs(
    _ a: PossibleValues, _ b: PossibleValues,
    _ check: (JSONValue, JSONValue) throws -> Bool
  ) -> PossibleValues {
    guard let a = a.values, let b = b.values else {
      return .flag(canBeTrue: true, canBeFalse: true)
    }
    let results = a.flatMap { a in b.compactMap { b in try? check(a, b) } }
    return .flag(canBeTrue: results.contains(true), canBeFalse: results.contains(false))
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
      // `String` の `contains` は、書記素クラスタ単位で比べるので、`\r\n` の中の `\n` を見つけない。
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
