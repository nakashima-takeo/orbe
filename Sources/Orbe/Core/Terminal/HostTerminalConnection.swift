import OrbeTerminalCore
import OrbeTerminalWire

final class HostTerminalConnection {
  enum Event: Equatable {
    case refused(Refusal)
    case title(String)
    case workingDirectory(String)
    case exited(ShellExit)
    case disconnected
  }

  init(descriptor: Int32, onEvent: @escaping (Event) -> Void) {
    fatalError("未実装")
  }

  func launch(
    _ launch: ShellLaunch, as id: TerminalID, size: TerminalSize,
    launchSettings: TerminalLaunchSettings, settings: TerminalSettings
  ) throws {
    fatalError("未実装")
  }

  func open(_ id: TerminalID, settings: TerminalSettings, isVisible: Bool) {
    fatalError("未実装")
  }

  func write(_ input: [UInt8]) { fatalError("未実装") }
  func resize(_ size: TerminalSize) { fatalError("未実装") }
  func apply(_ settings: TerminalSettings) { fatalError("未実装") }
  func setVisible(_ isVisible: Bool) { fatalError("未実装") }
  func clear() { fatalError("未実装") }
  func reset() { fatalError("未実装") }
  func stop() { fatalError("未実装") }
  func close() { fatalError("未実装") }
}
