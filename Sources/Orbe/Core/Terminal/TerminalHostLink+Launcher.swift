import Foundation

extension TerminalHostLink {
  static func runLauncher(
    in helpers: URL?, arguments: [String]
  ) async throws(ConnectFailure) -> pid_t {
    let app = helpers?.appendingPathComponent("OrbeTerminalHost.app", isDirectory: true)
    let launcher = helpers?.appendingPathComponent(
      "orbe-terminal-host-launcher", isDirectory: false)
    guard let app, let launcher,
      [app, launcher].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
    else { throw .notBundled }
    let process = Process()
    process.executableURL = launcher
    process.arguments = [app.path] + arguments
    let output = Pipe()
    process.standardOutput = output
    do {
      try process.run()
    } catch {
      throw .launchRejected(reason: error.localizedDescription)
    }
    // 終了は待たない。答えた後も、すべてのスレッドが終わるまでプロセスは残り、Mac の負荷が高いと数十秒かかる。
    let answer = await withTaskCancellationHandler {
      await firstLine(of: output.fileHandleForReading)
    } onCancel: {
      process.terminate()
    }
    // 答えずに終わったときは、端末ホストが起動したか分からないので、起動してすぐ終わったものとして扱う。
    guard !answer.isEmpty else { return -1 }
    guard let host = pid_t(answer) else { throw .launchRejected(reason: answer) }
    return host
  }

  private static func firstLine(of output: FileHandle) async -> String {
    let newline = UInt8(ascii: "\n")
    var received = Data()
    let source = DispatchSource.makeReadSource(
      fileDescriptor: output.fileDescriptor, queue: .main)
    await withCheckedContinuation { continuation in
      source.setEventHandler {
        let bytes = output.availableData
        received += bytes
        if bytes.isEmpty || bytes.contains(newline) { source.cancel() }
      }
      source.setCancelHandler { continuation.resume() }
      source.resume()
    }
    return String(bytes: received.prefix { $0 != newline }, encoding: .utf8) ?? ""
  }
}
