import Foundation

final class EditorLauncher {
  nonisolated(unsafe) static var shared = EditorLauncher()

  private static let guiEditors = ["code", "cursor", "windsurf", "zed", "subl"]

  private let resolver: () -> String?
  private let opener: (String, String) -> Void
  private var cached: String?

  init(
    resolve: @escaping () -> String? = { EditorLauncher.resolveUncached() },
    open: @escaping (String, String) -> Void = { EditorLauncher.launch($0, editor: $1) }
  ) {
    resolver = resolve
    opener = open
  }

  static func resolve() -> String? { shared.resolve() }

  static func open(_ path: String, editor: String) { shared.open(path, editor: editor) }

  func resolve() -> String? {
    if let cached { return cached }
    let result = resolver()
    cached = result
    return result
  }

  func open(_ path: String, editor: String) {
    opener(path, editor)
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

  private static func launch(_ path: String, editor: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: editor)
    process.arguments = [path]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = ShellPATH.shared.value()
    process.environment = environment
    try? process.run()
  }
}
