import Foundation

public struct TerminalHostPaths: Equatable, Sendable {
  fileprivate static let stateDirectoryOption = "--state-dir"

  public let stateDirectory: URL

  public init(stateDirectory: URL) {
    self.stateDirectory = stateDirectory
  }

  public init(controlSocket path: String) {
    self.init(
      stateDirectory: URL(fileURLWithPath: path, isDirectory: false).deletingLastPathComponent())
  }

  public var launchArguments: [String] { [Self.stateDirectoryOption, stateDirectory.path] }

  public var socket: String { path(of: "host.sock") }
  public var reportSocket: String { path(of: "report.sock") }

  private func path(of name: String) -> String {
    stateDirectory.appendingPathComponent(name, isDirectory: false).path
  }
}

public struct TerminalHostLaunch: Equatable, Sendable {
  public enum Mode: Equatable, Sendable {
    case start
    case resume(handover: Int32)
    case check(handover: Int32, report: Int32)
  }

  private static let handoverOption = "--handover"
  private static let checkOption = "--check"

  public let paths: TerminalHostPaths
  public let mode: Mode

  public init(paths: TerminalHostPaths, mode: Mode) {
    self.paths = paths
    self.mode = mode
  }

  public init?(commandLine: [String]) {
    var values: [String: String] = [:]
    var rest = commandLine.dropFirst()
    while let option = rest.popFirst() {
      guard
        [TerminalHostPaths.stateDirectoryOption, Self.handoverOption, Self.checkOption]
          .contains(option), let value = rest.popFirst(),
        values.updateValue(value, forKey: option) == nil
      else { return nil }
    }
    guard let path = values[TerminalHostPaths.stateDirectoryOption], !path.isEmpty else {
      return nil
    }
    paths = TerminalHostPaths(stateDirectory: URL(fileURLWithPath: path, isDirectory: true))
    switch (values[Self.handoverOption].map(Int32.init), values[Self.checkOption].map(Int32.init)) {
    case (nil, nil): mode = .start
    case (let handover??, nil): mode = .resume(handover: handover)
    case (let handover??, let report??): mode = .check(handover: handover, report: report)
    default: return nil
    }
  }

  public var arguments: [String] {
    let handover =
      switch mode {
      case .start: [String]()
      case .resume(let handover): [Self.handoverOption, String(handover)]
      case .check(let handover, let report):
        [Self.handoverOption, String(handover), Self.checkOption, String(report)]
      }
    return paths.launchArguments + handover
  }
}
