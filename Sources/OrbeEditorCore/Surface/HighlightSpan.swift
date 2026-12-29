import Foundation

public struct HighlightSpan: Equatable, Sendable {
  public let range: NSRange
  public let role: SyntaxRole

  public init(range: NSRange, role: SyntaxRole) {
    self.range = range
    self.role = role
  }
}
