import Foundation

public enum DesignTokensSourceScanner {
  private static let domains = [
    "Color", "Typography", "Opacity", "Space", "Radius", "Layout", "Stroke", "Motion",
  ]

  public static func isTokenFile(_ name: String) -> Bool {
    let pattern =
      #/DesignTokens(?:\+(?!(?:Glass|SwiftUI|HarnessTextMetrics)\.swift$)[^/]+)?\.swift/#
    return name.wholeMatch(of: pattern) != nil
  }

  private enum Scope {
    case theme
    case domain(String)
    case other

    var isDomain: Bool {
      if case .domain = self { return true }
      return false
    }
  }

  public static func declarations(in source: String, file: String) throws -> [String: [String]] {
    var lexer = Lexer(input: source.unicodeScalars[...], file: file)
    var tokens: [Substring] = []
    while let token = try lexer.next() { tokens.append(token) }

    var result: [String: [String]] = [:]
    var stack: [Scope] = []
    var conditions: [Substring] = []
    for (index, token) in tokens.enumerated() {
      let prefix = tokens[..<index]
      switch token {
      case "{":
        let scope = scope(for: prefix, parent: stack.last)
        if scope.isDomain, let condition = conditions.last {
          throw Diagnostic(file, condition, "デザイントークンは無条件の宣言のみ対象です。")
        }
        stack.append(scope)
      case "}":
        _ = stack.popLast()
      case "#if", "#elseif", "#else", "#endif":
        if stack.contains(where: \.isDomain) {
          throw Diagnostic(file, token, "デザイントークンは無条件の宣言のみ対象です。")
        }
        if token == "#if" { conditions.append(token) }
        if token == "#endif" { _ = conditions.popLast() }
      case "let", "var":
        guard case .domain(let domain) = stack.last else { continue }
        let modifiers = Modifiers(before: prefix)
        if modifiers.isStatic && !modifiers.isPrivate {
          var parser = BindingParser(rest: tokens[(index + 1)...], declaration: token, file: file)
          result[domain, default: []] += try parser.names()
        }
      default: break
      }
    }
    return result
  }

  private struct Modifiers {
    var isStatic = false
    var isPrivate = false

    init(before prefix: ArraySlice<Substring>) {
      var rest = prefix
      while let word = rest.popLast(), rest.last != "." {
        switch word {
        case "static": isStatic = true
        case "private", "fileprivate": isPrivate = true
        case ")" where rest.suffix(2) == ["(", "set"] || rest.suffix(2) == ["(", "unsafe"]:
          rest = rest.dropLast(3)
        case "internal", "public", "package", "open", "nonisolated", "final", "override",
          "dynamic", "lazy", "weak", "unowned":
          continue
        default: return
        }
      }
    }
  }

  private static func identifier(_ spelling: some StringProtocol) -> String {
    spelling.first == "`" ? String(spelling.dropFirst().dropLast()) : String(spelling)
  }

  private static func scope(for prefix: ArraySlice<Substring>, parent: Scope?) -> Scope {
    guard
      let index = prefix.lastIndex(where: { ["enum", "extension", "{", "}", ";"].contains($0) }),
      prefix[index] == "enum" || prefix[index] == "extension",
      !Modifiers(before: prefix[..<index]).isPrivate
    else { return .other }
    let path = prefix[(index + 1)...].prefix { $0 != ":" && $0 != "where" }.map(identifier)
    if prefix[index] == "enum" {
      if parent == nil, path == ["Theme"] { return .theme }
      guard case .theme = parent, path.count == 1 else { return .other }
    } else {
      let qualifier = path.dropLast()
      guard parent == nil, qualifier == ["Theme", "."] || qualifier == ["Orbe", ".", "Theme", "."]
      else { return .other }
    }
    guard let name = path.last, domains.contains(name) else { return .other }
    return .domain(name)
  }

  public static func generate(inputs: [URL], output: URL) throws {
    let files = try inputs.map { url in
      let source = try String(contentsOf: url, encoding: .utf8)
      let file = url.lastPathComponent
      return (file: file, tokens: try declarations(in: source, file: file))
    }
    var code = "@testable import Orbe\n\nenum DesignTokensCatalog {\n"
    for domain in domains {
      let method = domain.lowercased()
      let type = "[DesignTokenCatalogEntry<\(domain)TokenValue>]"
      var calls: [String] = []
      for (index, file) in files.enumerated() {
        guard let names = file.tokens[domain] else { continue }
        let function = "\(method)\(index)"
        calls.append("    entries.append(contentsOf: \(function)())")
        code += "  private static func \(function)() -> \(type) {\n    var entries: \(type) = []\n"
        for spelling in names {
          let name = identifier(spelling)
          let value = "\(domain)TokenValue.wrap(Theme.\(domain).\(spelling))"
          code += "    entries.append(DesignTokenCatalogEntry(name: \(String(reflecting: name)), "
          code += "file: \(String(reflecting: file.file)), value: \(value)))\n"
        }
        code += "    return entries\n  }\n"
      }
      code += "  static func \(method)() -> \(type) {\n    var entries: \(type) = []\n"
      code += calls.joined(separator: "\n") + "\n    return entries\n  }\n"
    }
    try (code + "}\n").write(to: output, atomically: true, encoding: .utf8)
  }
}

private struct BindingParser {
  var rest: ArraySlice<Substring>
  let declaration: Substring
  let file: String

  private var invalid: Diagnostic {
    Diagnostic(file, declaration, "デザイントークンの束縛または初期化式の範囲を特定できません。")
  }

  private static let boundaries: Set<Substring> = [
    ",", ";", "}", "let", "var", "func", "typealias", "case", "enum", "struct", "class",
    "subscript", "init", "static", "private", "fileprivate", "internal", "public", "package",
    "nonisolated", "@", "#if", "#elseif", "#else", "#endif",
  ]

  mutating func names() throws -> [String] {
    var names: [String] = []
    repeat {
      guard let name = rest.first, name != "_", isIdentifier(name) else {
        throw Diagnostic(file, rest.first ?? declaration, "デザイントークンの束縛には識別子を指定してください。")
      }
      let binding = rest
      names.append(String(rest.removeFirst()))
      let typed = consume(":")
      if typed && !consumeType() { throw invalid }
      if consume("=") {
        try skipInitializer()
      } else if typed, rest.first == "{" {
        try advance()
      } else if !typed {
        throw invalid
      }
      guard let next = rest.first, Self.boundaries.contains(next) else { throw invalid }
      if next != "," && next != ";" && next != "}" {
        let end = binding[rest.startIndex - 1].endIndex
        guard next.base[end..<next.startIndex].contains(where: \.isNewline) else { throw invalid }
      }
    } while consume(",")
    return names
  }

  private func isIdentifier(_ token: Substring) -> Bool {
    guard let first = token.unicodeScalars.first else { return false }
    return first.properties.isXIDStart || first == "_" || first == "`"
  }

  private mutating func consume(_ token: Substring) -> Bool {
    guard rest.first == token else { return false }
    rest.removeFirst()
    return true
  }

  private mutating func skipInitializer() throws {
    if rest.first == "if" {
      try skipIfExpression()
      return
    }
    var previous: Substring?
    while let token = rest.first {
      let member = previous == "." && isIdentifier(token)
      if !member && Self.boundaries.contains(token) { break }
      if !member && (token == "if" || token == "else" || token == "=") { throw invalid }
      previous = try advance()
      if isIdentifier(token), let angle = rest.first, angle == "<",
        token.endIndex == angle.startIndex
      {
        consumeSpecialization()
      }
    }
    guard let previous, let first = previous.unicodeScalars.first,
      isIdentifier(previous) || first.properties.numericType != nil
        || first == "\"" || first == "#" || [")", "]", "}", "!"].contains(previous)
    else { throw invalid }
  }

  private mutating func skipIfExpression() throws {
    while consume("if") {
      var previous: Substring?
      while let token = rest.first, token != "{" {
        guard ![";", "else", "static", "if"].contains(token) else { throw invalid }
        if token == ",", previous == nil || previous == "," { throw invalid }
        previous = try advance()
      }
      guard let previous, previous != ",", previous != "=", rest.first == "{" else { throw invalid }
      try advance()
      guard consume("else") else { throw invalid }
    }
    guard rest.first == "{" else { throw invalid }
    try advance()
  }

  @discardableResult
  private mutating func advance() throws -> Substring {
    var closing: [Substring] = []
    while let token = rest.popFirst() {
      switch token {
      case "(": closing.append(")")
      case "[": closing.append("]")
      case "{": closing.append("}")
      case ")", "]", "}":
        guard closing.popLast() == token else { throw invalid }
      default: break
      }
      if closing.isEmpty { return token }
    }
    throw invalid
  }

  private mutating func consumeSpecialization() {
    var candidate = self
    guard candidate.consumeTypeArguments(), let next = candidate.rest.first,
      [".", "(", "[", "{", "?", "!", ",", ";", "}"].contains(next)
    else { return }
    rest = candidate.rest
  }

  private mutating func consumeTypeArguments() -> Bool {
    guard consume("<") else { return false }
    repeat {
      guard consumeType() else { return false }
    } while consume(",")
    return consume(">")
  }

  private mutating func consumeTupleElements() -> Bool {
    if consume(")") { return true }
    repeat {
      if let label = rest.first, isIdentifier(label), rest.dropFirst().first == ":" {
        rest.removeFirst(2)
      }
      guard consumeType() else { return false }
    } while consume(",")
    return consume(")")
  }

  private mutating func consumeType() -> Bool {
    if consume("[") {
      return consumeType() && (!consume(":") || consumeType()) && consume("]")
    }
    if consume("(") {
      return consumeTupleElements() && (!consume("->") || consumeType())
    }
    repeat {
      guard let name = rest.popFirst(), isIdentifier(name) else { return false }
      if rest.first == "<" && !consumeTypeArguments() { return false }
    } while consume(".")
    return true
  }
}

private struct Diagnostic: Error, CustomStringConvertible {
  let description: String

  init(_ file: String, _ token: Substring, _ reason: String) {
    let line = token.base[..<token.startIndex].count(where: \.isNewline) + 1
    description = "\(file):\(line): error: \(reason)"
  }
}

private struct Lexer {
  var input: String.UnicodeScalarView.SubSequence
  let file: String

  mutating func next() throws -> Substring? {
    while let first = input.first {
      if first.properties.isWhitespace {
        input.removeFirst()
      } else if consume("//") {
        input = input.drop { !CharacterSet.newlines.contains($0) }
      } else if consume("/*") {
        try skipBlockComment()
      } else {
        let start = input
        if first == "\"" || (first == "#" && input.drop(while: { $0 == "#" }).first == "\"") {
          try skipString()
        } else if consume("`") {
          input = input.drop { $0 != "`" && !CharacterSet.newlines.contains($0) }
          guard consume("`") else {
            throw Diagnostic(file, Substring(start), "識別子のバッククォートが閉じていません。")
          }
        } else if !consumeOperator() {
          if first == "#" { input.removeFirst() }
          input = input.drop { $0.properties.isXIDContinue }
          if input.startIndex == start.startIndex { input.removeFirst() }
        }
        return Substring(start[..<input.startIndex])
      }
    }
    return nil
  }

  private mutating func consume(_ prefix: String) -> Bool {
    guard input.starts(with: prefix.unicodeScalars) else { return false }
    input = input.dropFirst(prefix.unicodeScalars.count)
    return true
  }

  private mutating func consumeOperator() -> Bool {
    consume("->") || consume("==") || consume("!=") || consume("<=") || consume(">=")
  }

  private mutating func skipBlockComment() throws {
    let start = input
    var depth = 1
    while !input.isEmpty && depth > 0 {
      if consume("/*") {
        depth += 1
      } else if consume("*/") {
        depth -= 1
      } else {
        input.removeFirst()
      }
    }
    if depth > 0 { throw Diagnostic(file, Substring(start), "ブロックコメントが閉じていません。") }
  }

  private mutating func skipString() throws {
    let start = input
    let hashes = String(input.prefix { $0 == "#" })
    input = input.dropFirst(hashes.count)
    guard consume("\"") else { return }
    let closing = (consume("\"\"") ? "\"\"\"" : "\"") + hashes
    let escape = "\\" + hashes
    while !input.isEmpty {
      if consume(closing) { return }
      if consume(escape) {
        if consume("(") {
          try skipInterpolation()
        } else {
          input = input.dropFirst()
        }
      } else {
        input.removeFirst()
      }
    }
    throw Diagnostic(file, Substring(start), "文字列リテラルが閉じていません。")
  }

  private mutating func skipInterpolation() throws {
    var depth = 1
    while depth > 0, let token = try next() {
      if token == "(" { depth += 1 }
      if token == ")" { depth -= 1 }
    }
  }
}
