/// 和を取れる要約（ゼロと加算）。木の節は子の要約の和を持ち、位置の探索は要約の成分で節を下る。
public protocol TreeSummary: Sendable, Equatable {
  static var zero: Self { get }
  static func + (lhs: Self, rhs: Self) -> Self
}

/// 木に載せる要素。要素ごとに要約を持つ。
public protocol TreeElement {
  associatedtype Summary: TreeSummary
  var summary: Summary { get }
}

extension TreeSummary {
  static func += (lhs: inout Self, rhs: Self) { lhs = lhs + rhs }
}
