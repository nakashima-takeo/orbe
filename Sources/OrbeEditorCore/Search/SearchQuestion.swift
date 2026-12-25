import Foundation

public struct SearchQuestion: Equatable, Sendable {
  public var needle: String
  public var rule: MatchRule

  public init(needle: String, rule: MatchRule) {
    self.needle = needle
    self.rule = rule
  }

  public static func of(
    _ selections: [NSRange], continuing: SearchQuestion?, in text: TextRope
  ) -> SearchQuestion? {
    if let continuing { return continuing }
    guard let primary = selections.first,
      selections.allSatisfy({ $0.length > 0 && NSMaxRange($0) <= text.length })
    else { return nil }
    let needle = text.substring(primary)
    if selections.count > 1 {
      let folded = needle.lowercased()
      for selection in selections.dropFirst()
      where text.substring(selection).lowercased() != folded {
        return nil
      }
    }
    return SearchQuestion(needle: needle, rule: .find)
  }
}
