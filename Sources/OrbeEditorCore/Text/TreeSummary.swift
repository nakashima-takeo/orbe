public protocol TreeSummary: Sendable, Equatable {
  static var zero: Self { get }
  static func + (lhs: Self, rhs: Self) -> Self
}

public protocol TreeElement {
  associatedtype Summary: TreeSummary
  var summary: Summary { get }
}

extension TreeSummary {
  static func += (lhs: inout Self, rhs: Self) { lhs = lhs + rhs }
}
