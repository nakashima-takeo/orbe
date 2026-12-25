import Foundation

public struct RowPosition: Hashable, Sendable {
  public let line: Int
  public let offset: Int

  public init(line: Int, offset: Int = 0) {
    self.line = line
    self.offset = offset
  }

  public static func head(of line: Int) -> RowPosition {
    RowPosition(line: line, offset: .min)
  }

  public static func lastSegment(of line: Int) -> RowPosition {
    RowPosition(line: line, offset: .max)
  }
}
