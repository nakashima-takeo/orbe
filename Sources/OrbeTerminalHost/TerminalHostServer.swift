import Darwin

public final class TerminalHostServer: @unchecked Sendable {
  private let listener: Int32
  private let allowedUser: uid_t

  public init(listener: Int32, allowedUser: uid_t = geteuid()) {
    self.listener = listener
    self.allowedUser = allowedUser
  }

  public func start() {
    fatalError("未実装")
  }
}
