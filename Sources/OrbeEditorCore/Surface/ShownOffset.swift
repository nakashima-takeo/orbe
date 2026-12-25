public struct ShownOffset: Hashable, Sendable, Strideable, ExpressibleByIntegerLiteral {
  @usableFromInline let raw: Int32

  @inlinable
  public init(_ count: Int) { raw = Int32(clamping: count) }

  @inlinable
  public init(integerLiteral value: Int32) { raw = value }

  @inlinable public var index: Int { Int(raw) }

  @inlinable
  public func distance(to other: ShownOffset) -> Int { Int(other.raw) - Int(raw) }

  @inlinable
  public func advanced(by count: Int) -> ShownOffset {
    ShownOffset(Int(raw) + Int(Int32(clamping: count)))
  }

  @inlinable
  public func relative(to start: ShownOffset) -> ShownOffset {
    ShownOffset(start.distance(to: self))
  }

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
  @inlinable
  public func relative(to start: ShownOffset) -> Range<ShownOffset> {
    lowerBound.relative(to: start)..<upperBound.relative(to: start)
  }

  @inlinable
  public func absolute(from start: ShownOffset) -> Range<ShownOffset> {
    lowerBound.absolute(from: start)..<upperBound.absolute(from: start)
  }
}
