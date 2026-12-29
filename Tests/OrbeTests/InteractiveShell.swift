import Foundation

enum InteractiveShell: String, CaseIterable {
  case zsh, bash

  func arguments(typed text: String, home: URL) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/\(rawValue)")
    process.arguments = self == .zsh ? ["-f", "-i"] : ["--noprofile", "--norc", "-i"]
    process.environment = [
      "HOME": home.path, "PATH": "/usr/bin:/bin", "TERM": "dumb", "LC_ALL": "en_US.UTF-8",
    ]
    process.currentDirectoryURL = home
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    try process.run()
    try stdin.fileHandleForWriting.write(contentsOf: Data("printf '%s\\0' \(text)\n".utf8))
    try stdin.fileHandleForWriting.close()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (String(data: output, encoding: .utf8) ?? "").components(separatedBy: "\0").dropLast()
  }
}
