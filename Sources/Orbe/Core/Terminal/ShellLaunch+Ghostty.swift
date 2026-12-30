import Foundation
import GhosttyKit
import OrbeTerminalCore

extension TerminalLaunch {
  func withGhosttyLaunch<Result>(
    in app: ghostty_app_t, _ body: (ghostty_launch_s) -> Result
  ) -> Result? {
    dispatchPrecondition(condition: .onQueue(.main))
    var owned: [UnsafeMutablePointer<CChar>] = []
    defer { owned.forEach { free($0) } }
    func retain(_ string: String) -> UnsafePointer<CChar> {
      let copy = strdup(string)!
      owned.append(copy)
      return UnsafePointer(copy)
    }

    var config = ghostty_surface_config_new()
    config.working_directory = retain(cwd)
    if let command { config.command = retain(command) }
    var variables = env.map { ghostty_env_var_s(key: retain($0.key), value: retain($0.value)) }
    return variables.withUnsafeMutableBufferPointer { variables in
      config.env_vars = variables.baseAddress
      config.env_var_count = variables.count
      guard let launch = ghostty_launch_new(app, &config) else { return nil }
      defer { ghostty_launch_free(launch) }
      return body(launch.pointee)
    }
  }
}

extension ghostty_launch_s {
  var initialTitle: String? { title.map { String(cString: $0) } }
}

extension ShellLaunch {
  init(_ launch: ghostty_launch_s) {
    self.init(
      arguments: Self.strings(launch.argv), environment: Self.strings(launch.env),
      workingDirectory: launch.working_directory.map { String(cString: $0) },
      input: launch.input.map {
        Array(UnsafeRawBufferPointer(start: $0, count: Int(launch.input_len)))
      } ?? [])
  }

  private static func strings(
    _ array: UnsafePointer<UnsafePointer<CChar>?>?
  ) -> [[UInt8]] {
    guard var next = array else { return [] }
    var strings: [[UInt8]] = []
    while let string = next.pointee {
      strings.append(Array(UnsafeRawBufferPointer(start: string, count: strlen(string))))
      next += 1
    }
    return strings
  }
}
