import OrbeTerminalCore

final class HostScreen {
  init(
    _ surface: GhosttySurface, connection: HostTerminalConnection, arguments: [[UInt8]],
    staysOpenAfterExit: Bool
  ) {
    fatalError("未実装")
  }

  func start(size: TerminalSize?) { fatalError("未実装") }
  func stop() { fatalError("未実装") }
}
