import Foundation

/// 端末で使われる対話シェル。入力の行に置かれた文字列を、実物が引数としてどう読むかを観測する（テストクラスではない
/// 支援ファイル）。pipe で起動した対話シェルは、履歴の展開も端末と同じく行う。
enum InteractiveShell: String, CaseIterable {
  case zsh, bash

  /// コマンドの引数の位置に `text` を打って ↵ を押したとき、コマンドが受け取る引数の列。環境は引き継がず、設定ファイルを
  /// 読ませない。`home` には使い捨てのフォルダを渡す（シェルが履歴を書き込む）。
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
