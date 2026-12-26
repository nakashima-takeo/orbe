import Foundation

public struct TerminalHostPaths: Equatable, Sendable {
  private static let stateDirectoryOption = "--state-dir"

  public let stateDirectory: URL

  public init(stateDirectory: URL) {
    self.stateDirectory = stateDirectory
  }

  public init?(arguments: [String]) {
    guard
      let path = arguments.drop(while: { $0 != Self.stateDirectoryOption }).dropFirst().first,
      !path.isEmpty
    else { return nil }
    stateDirectory = URL(fileURLWithPath: path, isDirectory: true)
  }

  public var launchArguments: [String] { [Self.stateDirectoryOption, stateDirectory.path] }

  public var socket: String {
    stateDirectory.appendingPathComponent("host.sock", isDirectory: false).path
  }
}
