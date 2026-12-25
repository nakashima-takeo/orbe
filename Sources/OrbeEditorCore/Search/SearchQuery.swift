import Foundation

public struct SearchQuery: Equatable, Sendable, Codable {
  public var pattern: String
  public var matchCase: Bool
  public var wholeWord: Bool
  public var isRegex: Bool

  public init(
    pattern: String = "", matchCase: Bool = false, wholeWord: Bool = false, isRegex: Bool = false
  ) {
    self.pattern = pattern
    self.matchCase = matchCase
    self.wholeWord = wholeWord
    self.isRegex = isRegex
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    pattern = (try? c.decodeIfPresent(String.self, forKey: .pattern)) ?? ""
    matchCase = (try? c.decodeIfPresent(Bool.self, forKey: .matchCase)) ?? false
    wholeWord = (try? c.decodeIfPresent(Bool.self, forKey: .wholeWord)) ?? false
    isRegex = (try? c.decodeIfPresent(Bool.self, forKey: .isRegex)) ?? false
  }

  public var isEmpty: Bool { pattern.isEmpty }

  public struct Invalid: Error, Equatable {}

  public func compiled() throws -> CompiledSearchQuery {
    var source = isRegex ? pattern : Self.escaped(pattern)
    if wholeWord {
      if let first = pattern.unicodeScalars.first, Self.isWordScalar(first) {
        source = "\\b" + source
      }
      if let last = pattern.unicodeScalars.last, Self.isWordScalar(last) { source += "\\b" }
    }
    if !matchCase { source = "(?i)" + source }
    guard let regex = try? NSRegularExpression(pattern: source) else { throw Invalid() }
    return CompiledSearchQuery(regex: regex, pcre: "(*UCP)(*ANYCRLF)" + source)
  }

  public static func escaped(_ literal: String) -> String {
    var out = ""
    for scalar in literal.unicodeScalars {
      if specials.contains(scalar) { out.append("\\") }
      out.unicodeScalars.append(scalar)
    }
    return out
  }

  private static let specials = Set("\\^$.|?*+()[]{}".unicodeScalars)

  static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
    scalar == "_" || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
      || ("0"..."9").contains(scalar)
  }
}

public struct CompiledSearchQuery: Sendable {
  public let regex: NSRegularExpression
  public let pcre: String
}
