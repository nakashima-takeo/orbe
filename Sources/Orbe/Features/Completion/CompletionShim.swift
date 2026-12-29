import Foundation

enum CompletionShim {
  static func isShimDirectory(_ path: String) -> Bool {
    FileManager.default.isReadableFile(
      atPath: URL(fileURLWithPath: path).appendingPathComponent("orbe-completion.zsh").path)
  }

  static var directoryPath: String? {
    guard let resources = BundledResources.root else { return nil }
    let dir = resources.appendingPathComponent("zsh")
    let hasEntry = FileManager.default.isReadableFile(
      atPath: dir.appendingPathComponent(".zshenv").path)
    return hasEntry && isShimDirectory(dir.path) ? dir.path : nil
  }

  static func userZdotdir(
    in env: [String: String] = ProcessInfo.processInfo.environment
  ) -> String? {
    for key in ["ZDOTDIR", "ORBE_USER_ZDOTDIR"] {
      if let value = env[key], !value.isEmpty, !isShimDirectory(value) { return value }
    }
    return nil
  }

  static func environmentChanges(
    in env: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String?] {
    guard let dir = directoryPath else { return [:] }
    return ["ORBE_USER_ZDOTDIR": userZdotdir(in: env), "ZDOTDIR": dir]
  }
}
