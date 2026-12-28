public struct ShellExit: Equatable, Sendable {
  public enum Status: Equatable, Sendable {
    case code(Int32)
    case signal(Int32)
  }

  public let status: Status
  public let runtime: Duration

  public init(status: Status, runtime: Duration) {
    self.status = status
    self.runtime = runtime
  }
}
