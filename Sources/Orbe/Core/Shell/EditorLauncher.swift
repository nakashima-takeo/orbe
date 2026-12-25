import Foundation

enum EditorLauncher {
  private static let guiEditors = ["code", "cursor", "windsurf", "zed", "subl"]

  private static var cached: String?

  static func resolve() -> String? {
    if let cached { return cached }
    let result = resolveUncached()
    cached = result
    return result
  }

  private static func resolveUncached() -> String? {
    let path = ShellPATH.shared.value()
    let env = ProcessInfo.processInfo.environment

    for key in ["VISUAL", "EDITOR"] {
      guard let raw = env[key]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { continue }
      let command = raw.split(separator: " ").first.map(String.init) ?? raw
      let name = (command as NSString).lastPathComponent
      guard guiEditors.contains(name) else { continue }
      if let resolved = locate(command, in: path) { return resolved }
    }

    for name in guiEditors {
      if let resolved = locate(name, in: path) { return resolved }
    }
    return nil
  }

  private static func locate(_ command: String, in path: String) -> String? {
    let fm = FileManager.default
    if command.hasPrefix("/") {
      return fm.isExecutableFile(atPath: command) ? command : nil
    }
    for dir in path.split(separator: ":").map(String.init) {
      let candidate = (dir as NSString).appendingPathComponent(command)
      if fm.isExecutableFile(atPath: candidate) { return candidate }
    }
    return nil
  }

  static func open(_ path: String, editor: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: editor)
    process.arguments = [path]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = ShellPATH.shared.value()
    process.environment = environment
    try? process.run()
  }
}
