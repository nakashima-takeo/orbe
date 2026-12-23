import Foundation

/// 条件式と `{{...}}` の中身の構文解析。
struct ExpressionParser {
  private let text: [Unicode.Scalar]
  private(set) var index: Int
  private var depth = 0
  /// 値と `??` だけを受け付ける。
  private var onlyValues = false

  /// 入れ子の上限。深い入れ子で再帰が深くなり、スタックがあふれるのを防ぐ。
  private static let longestNest = 32

  init(_ text: String) { self.init(Array(text.unicodeScalars), at: 0) }

  init(_ text: [Unicode.Scalar], at index: Int) {
    self.text = text
    self.index = index
  }

  /// 全体で 1 つの条件。
  mutating func parseCondition() throws(ExpressionSyntaxError) -> JobExpression.Node {
    let node = try parseOr()
    skipSpaces()
    guard index == text.count else { throw unexpected() }
    return node
  }

  /// `{{` の直後から `}}` まで。
  mutating func parsePlaceholder() throws(ExpressionSyntaxError) -> JobExpression.Node {
    onlyValues = true
    let node = try parseOperand()
    try expect("}}")
    return node
  }

  private mutating func parseOr() throws(ExpressionSyntaxError) -> JobExpression.Node {
    var nodes = [try parseAnd()]
    while take("||") { nodes.append(try parseAnd()) }
    return nodes.count == 1 ? nodes[0] : .or(nodes)
  }

  private mutating func parseAnd() throws(ExpressionSyntaxError) -> JobExpression.Node {
    var nodes = [try parseNot()]
    while take("&&") { nodes.append(try parseNot()) }
    return nodes.count == 1 ? nodes[0] : .and(nodes)
  }

  private mutating func parseNot() throws(ExpressionSyntaxError) -> JobExpression.Node {
    guard take("!") else { return try parseComparison() }
    try enterNest()
    defer { depth -= 1 }
    return .not(try parseNot())
  }

  private mutating func parseComparison() throws(ExpressionSyntaxError) -> JobExpression.Node {
    let left = try parseOperand()
    for comparison in JobExpression.Comparison.allCases where take(comparison.rawValue) {
      return .compare(comparison, left, try parseOperand())
    }
    if takeWord("contains") { return .contains(left, try parseOperand()) }
    if takeWord("in") { return .contains(try parseOperand(), left) }
    return left
  }

  private mutating func parseOperand() throws(ExpressionSyntaxError) -> JobExpression.Node {
    let first = try parsePrimary()
    guard take("??") else { return first }
    try enterNest()
    defer { depth -= 1 }
    return .fallback(first, try parseOperand())
  }

  private mutating func parsePrimary() throws(ExpressionSyntaxError) -> JobExpression.Node {
    skipSpaces()
    guard let next = peek() else { throw unexpected() }
    if next == "[" || (next == "(" && !onlyValues) { return try parseNest() }
    if isQuote(next) { return .literal(.string(try parseString())) }
    if next == "-" || ("0"..."9").contains(next) { return .literal(.number(try parseNumber())) }
    let start = index
    let word = takeName()
    switch word {
    case "true": return .literal(.bool(true))
    case "false": return .literal(.bool(false))
    case "null": return .literal(.null)
    case "params", "steps", "trigger", "run":
      return .reference(try parseReference(word, from: start))
    case "": throw unexpected()
    default:
      throw error(
        "unknown name \"\(word)\" (values start with params, steps, trigger or run)", at: start)
    }
  }

  /// `(…)` と `[…]`。
  private mutating func parseNest() throws(ExpressionSyntaxError) -> JobExpression.Node {
    try enterNest()
    defer { depth -= 1 }
    if take("(") {
      let node = try parseOr()
      try expect(")")
      return node
    }
    try expect("[")
    if take("]") { return .list([]) }
    var items = [try parseOperand()]
    while take(",") { items.append(try parseOperand()) }
    try expect("]")
    return .list(items)
  }

  private mutating func enterNest() throws(ExpressionSyntaxError) {
    guard depth < Self.longestNest else {
      throw error("nested more than \(Self.longestNest) levels", at: index)
    }
    depth += 1
  }

  private mutating func parseReference(
    _ root: String, from start: Int
  ) throws(ExpressionSyntaxError) -> JobReference {
    var keys: [JobReference.Key] = []
    while let key = try parseKey() { keys.append(key) }
    guard let reference = Self.reference(root, keys) else {
      throw error(
        "unknown value (use params.<name>, steps.<id>.status|exitCode|output|json, "
          + "trigger.id, trigger.kind, trigger.payload or run.artifacts)", at: start)
    }
    return reference
  }

  private static func reference(_ root: String, _ keys: [JobReference.Key]) -> JobReference? {
    switch (root, keys.first) {
    case ("params", .field(let name)): .param(name, Array(keys.dropFirst()))
    case ("steps", .field(let id)): stepField(keys.dropFirst()).map { .step(id, $0) }
    case ("trigger", .field("payload")): .payload(Array(keys.dropFirst()))
    case ("trigger", .field("id")) where keys.count == 1: .triggerID
    case ("trigger", .field("kind")) where keys.count == 1: .triggerKind
    case ("run", .field("artifacts")) where keys.count == 1: .artifacts
    default: nil
    }
  }

  private static func stepField(_ keys: ArraySlice<JobReference.Key>) -> JobReference.StepField? {
    switch keys.first {
    case .field("json"): .json(Array(keys.dropFirst()))
    case .field("status") where keys.count == 1: .status
    case .field("exitCode") where keys.count == 1: .exitCode
    case .field("output") where keys.count == 1: .output
    default: nil
    }
  }

  /// `.name`・`['name']`・`[0]`。
  private mutating func parseKey() throws(ExpressionSyntaxError) -> JobReference.Key? {
    if peek() == "." {
      index += 1
      let name = takeName()
      guard !name.isEmpty else { throw unexpected() }
      return .field(name)
    }
    guard peek() == "[" else { return nil }
    index += 1
    skipSpaces()
    let key: JobReference.Key
    if let next = peek(), isQuote(next) {
      key = .field(try parseString())
    } else {
      let start = index
      guard let number = Int(takeName()), number >= 0 else {
        throw error("expected a quoted name or an index", at: start)
      }
      key = .index(number)
    }
    try expect("]")
    return key
  }

  private mutating func parseString() throws(ExpressionSyntaxError) -> String {
    let start = index
    let quote = peek()
    index += 1
    var result = String.UnicodeScalarView()
    while let scalar = peek() {
      index += 1
      if scalar == quote { return String(result) }
      guard scalar == "\\" else {
        result.append(scalar)
        continue
      }
      switch peek() {
      case "n": result.append("\n")
      case "t": result.append("\t")
      case let escaped? where escaped == "\\" || isQuote(escaped): result.append(escaped)
      default:
        throw error("unknown escape in a string (use \\\\, \\', \\\", \\n or \\t)", at: index - 1)
      }
      index += 1
    }
    throw error("the string is not closed", at: start)
  }

  private mutating func parseNumber() throws(ExpressionSyntaxError) -> Decimal {
    let start = index
    while let scalar = peek(), isNameScalar(scalar) || scalar == "." || scalar == "+" { index += 1 }
    let literal = string(from: start)
    // JSON の数と同じ書き方だけを受け付ける。
    guard let number = try? JSONDecoder().decode(Decimal.self, from: Data(literal.utf8)) else {
      throw error("\"\(literal)\" is not a number", at: start)
    }
    return number
  }

  // MARK: - 文字

  private func peek() -> Unicode.Scalar? { index < text.count ? text[index] : nil }

  private func isQuote(_ scalar: Unicode.Scalar) -> Bool { scalar == "'" || scalar == "\"" }

  private func string(from start: Int) -> String {
    String(String.UnicodeScalarView(text[start..<index]))
  }

  private mutating func skipSpaces() {
    while let scalar = peek(), scalar.properties.isWhitespace { index += 1 }
  }

  private mutating func takeName() -> String {
    let start = index
    while let scalar = peek(), isNameScalar(scalar) { index += 1 }
    return string(from: start)
  }

  private mutating func take(_ symbol: String) -> Bool {
    skipSpaces()
    guard text[index...].starts(with: symbol.unicodeScalars) else { return false }
    index += symbol.unicodeScalars.count
    return true
  }

  private mutating func takeWord(_ word: String) -> Bool {
    skipSpaces()
    let start = index
    if takeName() == word { return true }
    index = start
    return false
  }

  private mutating func expect(_ symbol: String) throws(ExpressionSyntaxError) {
    guard take(symbol) else { throw error("expected \"\(symbol)\", got \(found)", at: index) }
  }

  private func unexpected() -> ExpressionSyntaxError { error("unexpected \(found)", at: index) }

  private var found: String { peek().map { "\"\($0)\"" } ?? "end of text" }

  private func error(_ reason: String, at index: Int) -> ExpressionSyntaxError {
    ExpressionSyntaxError(position: index + 1, reason: reason)
  }
}
