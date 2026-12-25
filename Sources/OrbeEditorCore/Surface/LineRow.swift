import Foundation

public struct LineRow: Hashable, Sendable {
  public let line: Int
  public let offset: Int
  public let segment: Int

  public init(line: Int, offset: Int = 0, segment: Int = 0) {
    self.line = line
    self.offset = offset
    self.segment = segment
  }
}
