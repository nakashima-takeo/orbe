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
    var lexer = Lexer(input: source[...], file: file)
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
          result[domain, default: []] += try bindings(in: tokens[index...], file: file)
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

  private static func scope(for prefix: ArraySlice<Substring>, parent: Scope?) -> Scope {
    let count: Int
    let scope: Scope
    if parent == nil, prefix.suffix(2) == ["enum", "Theme"] {
      count = 2
      scope = .theme
    } else {
      guard let name = prefix.last, domains.contains(String(name)) else { return .other }
      switch parent {
      case .theme where prefix.suffix(2) == ["enum", name]:
        count = 2
      case nil where prefix.suffix(4) == ["extension", "Theme", ".", name]:
        count = 4
      case nil where prefix.suffix(6) == ["extension", "Orbe", ".", "Theme", ".", name]:
        count = 6
      default: return .other
      }
      scope = .domain(String(name))
    }
    return Modifiers(before: prefix.dropLast(count)).isPrivate ? .other : scope
  }

  private static func bindings(in declaration: ArraySlice<Substring>, file: String) throws
    -> [String]
  {
    var rest = declaration
    var names: [String] = []
    while let separator = rest.popFirst() {
      guard let name = rest.first, name != "_", let first = name.first,
        first.isLetter || first == "_" || first == "`"
      else {
        throw Diagnostic(file, rest.first ?? separator, "デザイントークンの束縛には識別子を指定してください。")
      }
      names.append(String(name))
      skipBindingValue(in: &rest)
      if rest.first != "," { break }
    }
    return names
  }

  private static func skipBindingValue(in rest: inout ArraySlice<Substring>) {
    var depth = 0
    var previous = rest.removeFirst()
    while let token = rest.first {
      if depth == 0 {
        switch token {
        case ",", ";", "}": return
        case "let", "var", "func", "typealias", "case", "enum", "struct", "class", "subscript",
          "init":
          if previous != "." { return }
        case "<":
          if let end = genericEnd(in: rest) {
            rest = rest[end...]
          }
        default: break
        }
      }
      switch token {
      case "(", "[", "{": depth += 1
      case ")", "]", "}": depth -= 1
      default: break
      }
      previous = rest.removeFirst()
    }
  }

  private static func genericEnd(in tokens: ArraySlice<Substring>) -> Int? {
    var depth = 0
    for index in tokens.indices {
      switch tokens[index] {
      case "<": depth += 1
      case ">":
        depth -= 1
        if depth == 0 { return index }
      case "=", ";", "{", "}", "let", "var": return nil
      default: break
      }
    }
    return nil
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
          let name = spelling.first == "`" ? String(spelling.dropFirst().dropLast()) : spelling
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

private struct Diagnostic: Error, CustomStringConvertible {
  let description: String

  init(_ file: String, _ token: Substring, _ reason: String) {
    let line = token.base[..<token.startIndex].count(where: \.isNewline) + 1
    description = "\(file):\(line): error: \(reason)"
  }
}

private struct Lexer {
  var input: Substring
  let file: String

  mutating func next() throws -> Substring? {
    while let first = input.first {
      if first.isWhitespace {
        input.removeFirst()
      } else if consume("//") {
        input = input.drop { !$0.isNewline }
      } else if consume("/*") {
        skipBlockComment()
      } else if first == "\"" || (first == "#" && input.drop(while: { $0 == "#" }).first == "\"") {
        try skipString()
      } else {
        let start = input.startIndex
        if consume("`") {
          input = input.drop { $0 != "`" && !$0.isNewline }
          guard consume("`") else {
            throw Diagnostic(file, input.base[start...], "識別子のバッククォートが閉じていません。")
          }
        } else if !consume("->") {
          if first == "#" { input.removeFirst() }
          input = input.drop { $0 == "_" || $0.isLetter || $0.isNumber }
          if input.startIndex == start { input.removeFirst() }
        }
        return input.base[start..<input.startIndex]
      }
    }
    return nil
  }

  private mutating func consume(_ prefix: String) -> Bool {
    guard input.hasPrefix(prefix) else { return false }
    input = input.dropFirst(prefix.count)
    return true
  }

  private mutating func skipBlockComment() {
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
  }

  private mutating func skipString() throws {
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
  }

  private mutating func skipInterpolation() throws {
    var depth = 1
    while depth > 0, let token = try next() {
      if token == "(" { depth += 1 }
      if token == ")" { depth -= 1 }
    }
  }
}
