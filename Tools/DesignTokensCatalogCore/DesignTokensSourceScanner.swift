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
  }

  public static func declarations(in source: String) -> [String: [String]] {
    var lexer = Lexer(input: source.unicodeScalars[...])
    var result: [String: [String]] = [:]
    var stack: [Scope] = []
    var header: [String] = []
    while let token = lexer.next() {
      switch token {
      case "{":
        stack.append(scope(for: header, parent: stack.last))
        header.removeAll(keepingCapacity: true)
      case "}":
        _ = stack.popLast()
        header.removeAll(keepingCapacity: true)
      case ";":
        header.removeAll(keepingCapacity: true)
      case "let", "var":
        if case .domain(let domain) = stack.last, header.last == "static",
          !isPrivate(header), let name = lexer.next()
        {
          result[domain, default: []].append(name)
        }
        header.removeAll(keepingCapacity: true)
      default:
        header.append(token)
      }
    }
    return result
  }

  private static func isPrivate(_ header: [String]) -> Bool {
    header.indices.contains { index in
      let token = header[index]
      return (token == "private" || token == "fileprivate")
        && !header.dropFirst(index + 1).starts(with: ["(", "set", ")"])
    }
  }

  private static func scope(for header: [String], parent: Scope?) -> Scope {
    guard !isPrivate(header) else { return .other }
    if parent == nil, header.suffix(2) == ["enum", "Theme"] { return .theme }
    guard let name = header.last, domains.contains(name) else { return .other }
    switch parent {
    case .theme where header.suffix(2) == ["enum", name]:
      return .domain(name)
    case nil
    where header.suffix(4) == ["extension", "Theme", ".", name]
      || header.suffix(6) == ["extension", "Orbe", ".", "Theme", ".", name]:
      return .domain(name)
    default:
      return .other
    }
  }

  public static func generate(inputs: [URL], output: URL) throws {
    let files = try inputs.map { url in
      let source = try String(contentsOf: url, encoding: .utf8)
      return (file: url.lastPathComponent, tokens: declarations(in: source))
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
        for name in names {
          let value = "\(domain)TokenValue.wrap(Theme.\(domain).\(name))"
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

private struct Lexer {
  var input: Substring.UnicodeScalarView

  mutating func next() -> String? {
    while let first = input.first {
      if first.properties.isWhitespace {
        input.removeFirst()
      } else if consume("//") {
        input = input.drop { $0 != "\n" && $0 != "\r" }
      } else if consume("/*") {
        skipBlockComment()
      } else if first == "\"" || first == "#" {
        skipString()
      } else {
        let word = input.prefix { $0 == "_" || CharacterSet.alphanumerics.contains($0) }
        guard !word.isEmpty else { return String(input.removeFirst()) }
        input = input[word.endIndex...]
        return String(word)
      }
    }
    return nil
  }

  private mutating func consume(_ prefix: String) -> Bool {
    guard input.starts(with: prefix.unicodeScalars) else { return false }
    input = input.dropFirst(prefix.unicodeScalars.count)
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

  private mutating func skipString() {
    let hashes = String(input.prefix { $0 == "#" })
    input = input.dropFirst(hashes.count)
    guard consume("\"") else { return }
    let closing = (consume("\"\"") ? "\"\"\"" : "\"") + hashes
    let escape = "\\" + hashes
    while !input.isEmpty {
      if consume(closing) { return }
      if consume(escape) {
        if consume("(") {
          skipInterpolation()
        } else {
          input = input.dropFirst()
        }
      } else {
        input.removeFirst()
      }
    }
  }

  private mutating func skipInterpolation() {
    var depth = 1
    while depth > 0, let token = next() {
      if token == "(" { depth += 1 }
      if token == ")" { depth -= 1 }
    }
  }
}
