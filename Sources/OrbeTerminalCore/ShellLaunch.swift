public struct ShellLaunch: Equatable, Sendable {
  public var arguments: [[UInt8]]
  public var environment: [[UInt8]]
  public var workingDirectory: String?
  public var input: [UInt8]

  public init(
    arguments: [[UInt8]], environment: [[UInt8]], workingDirectory: String?, input: [UInt8]
  ) {
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
    self.input = input
  }
}

public struct TerminalSize: Equatable, Sendable {
  public var columns: UInt16
  public var rows: UInt16
  public var cellWidth: UInt32
  public var cellHeight: UInt32

  public init(columns: UInt16, rows: UInt16, cellWidth: UInt32, cellHeight: UInt32) {
    self.columns = columns
    self.rows = rows
    self.cellWidth = cellWidth
    self.cellHeight = cellHeight
  }
}

public struct TerminalLaunchSettings: Equatable, Sendable {
  public enum GraphemeWidth: CaseIterable, Sendable {
    case unicode
    case legacy
  }

  public var scrollbackByteLimit: UInt?
  public var scrollbackLineLimit: UInt?
  public var graphemeWidth: GraphemeWidth

  public init(
    scrollbackByteLimit: UInt?, scrollbackLineLimit: UInt?, graphemeWidth: GraphemeWidth
  ) {
    self.scrollbackByteLimit = scrollbackByteLimit
    self.scrollbackLineLimit = scrollbackLineLimit
    self.graphemeWidth = graphemeWidth
  }
}
