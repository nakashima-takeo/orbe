/// 描く位置——1 行の、描く字の列の中の位置（UTF-16）。文書の列（`Int`）とは別の型で、行き来は、行ごとの対応（エンジンの
/// `ShownMap`）を通す。位置どうしの引き算は定義しない——位置は整数の定数で書けるので、引き算があると `start - 1` が `Int` として
/// 通り、列に混ざる。距離は `distance(to:)` か区間の `count` で得る。
@frozen
public struct ShownOffset: Hashable, Sendable, Strideable, ExpressibleByIntegerLiteral {
  @usableFromInline let raw: Int32

  /// 列の頭から `count` 番目（Int32 に収まらない位置は、最も後ろの位置）。
  @inlinable
  public init(_ count: Int) { raw = Int32(clamping: count) }

  @inlinable
  public init(integerLiteral value: Int32) { raw = value }

  /// 描く字の列の添字。
  @inlinable public var index: Int { Int(raw) }

  @inlinable
  public func distance(to other: ShownOffset) -> Int { Int(other.raw) - Int(raw) }

  /// `count` だけ離れた位置（Int32 に収まらない位置は、端の位置）。
  @inlinable
  public func advanced(by count: Int) -> ShownOffset {
    ShownOffset(Int(raw) + Int(Int32(clamping: count)))
  }

  /// 行の頭からの位置を、段の頭 `start` から数えた位置に直す。
  @inlinable
  public func relative(to start: ShownOffset) -> ShownOffset {
    ShownOffset(start.distance(to: self))
  }

  /// 段の頭 `start` から数えた位置を、行の頭からの位置に直す。
  @inlinable
  public func absolute(from start: ShownOffset) -> ShownOffset { start.advanced(by: Int(raw)) }

  @inlinable
  public static func < (a: ShownOffset, b: ShownOffset) -> Bool { a.raw < b.raw }

  @inlinable
  public static func + (offset: ShownOffset, count: Int) -> ShownOffset {
    offset.advanced(by: count)
  }

  @inlinable
  public static func - (offset: ShownOffset, count: Int) -> ShownOffset {
    offset.advanced(by: -count)
  }
}

extension Range<ShownOffset> {
  /// 行の頭からの区間を、段の頭 `start` から数えた区間に直す。
  @inlinable
  public func relative(to start: ShownOffset) -> Range<ShownOffset> {
    lowerBound.relative(to: start)..<upperBound.relative(to: start)
  }

  /// 段の頭 `start` から数えた区間を、行の頭からの区間に直す。
  @inlinable
  public func absolute(from start: ShownOffset) -> Range<ShownOffset> {
    lowerBound.absolute(from: start)..<upperBound.absolute(from: start)
  }
}
