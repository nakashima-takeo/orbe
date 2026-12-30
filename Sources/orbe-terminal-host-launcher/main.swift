import AppKit

// 端末ホストを LaunchServices から起動し、そのプロセス番号を書き出して終わる。起動できなければ、理由を書き出す。
//
//   orbe-terminal-host-launcher <OrbeTerminalHost.app> <端末ホストの引数>...
//
// 端末ホストは LaunchServices に登録しないので、起動の完了は、端末ホストが先に終わらない限り、約 30 秒たたないと返らない。
// その間は、頼んだプロセスから、ほかのアプリも起動できない。そこで、Orbe とは別のプロセスから頼み、完了を待たずに、
// 動いているプロセスの中から見つける。macOS は、隔離の印が付いたアプリを別の場所から起動することがあるので、実行ファイルのパスは
// アプリの中の部分だけを比べ、state ディレクトリを含む引数と合わせて見分ける。同じ state ディレクトリの、終わる途中の端末ホストは、頼む前の一覧で除く。
let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let executable = "/OrbeTerminalHost.app/Contents/MacOS/orbe-terminal-host"
let configuration = NSWorkspace.OpenConfiguration()
configuration.arguments = Array(CommandLine.arguments.dropFirst(2))
configuration.createsNewApplicationInstance = true
configuration.activates = false
configuration.addsToRecentItems = false
configuration.promptsUserIfNeeded = false

func finish(_ answer: String) -> Never {
  let line = answer.split(whereSeparator: \.isNewline).joined(separator: " ") + "\n"
  FileHandle.standardOutput.write(Data(line.utf8))
  // exit は、AppKit のスレッドが動いているうちに静的な変数を破棄する。
  _exit(0)
}

func ownProcesses() -> Set<pid_t> {
  let stride = MemoryLayout<pid_t>.stride
  func list(into pids: UnsafeMutableRawPointer?, size: Int) -> Int {
    Int(proc_listpids(UInt32(PROC_UID_ONLY), getuid(), pids, Int32(size)))
  }
  var pids = [pid_t](repeating: 0, count: max(0, list(into: nil, size: 0)) / stride * 2)
  let filled = list(into: &pids, size: pids.count * stride)
  return Set(pids.prefix(max(0, filled) / stride))
}

// 引数の後ろには環境変数が続くので、引数の数だけを読む。
func launch(of process: pid_t) -> (path: String, arguments: [String])? {
  var name = [CTL_KERN, KERN_PROCARGS2, process]
  var size = 0
  guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return nil }
  var bytes = [UInt8](repeating: 0, count: size)
  let header = MemoryLayout<Int32>.size
  guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > header else { return nil }
  let count = bytes.withUnsafeBytes { $0.load(as: Int32.self) }
  var rest = bytes[header..<size]
  func next() -> String {
    let text = rest.prefix { $0 != 0 }
    rest = rest.dropFirst(text.count + 1)
    return String(bytes: text, encoding: .utf8) ?? ""
  }
  let path = next()
  rest = rest.drop { $0 == 0 }
  return (path, (0..<count).map { _ in next() })
}

@MainActor func isLaunchedHost(_ process: pid_t) -> Bool {
  guard let (path, arguments) = launch(of: process) else { return false }
  return path.hasSuffix(executable)
    && arguments.dropFirst().elementsEqual(configuration.arguments)
}

let runningBefore = ownProcesses()
NSWorkspace.shared.openApplication(at: app, configuration: configuration) { host, error in
  let host = host?.processIdentifier ?? -1
  let failure = error?.localizedDescription
  DispatchQueue.main.async {
    finish(failure ?? "\(host)")
  }
}
let search = DispatchSource.makeTimerSource(queue: .main)
search.schedule(deadline: .now(), repeating: .milliseconds(10))
search.setEventHandler {
  let launched = ownProcesses().subtracting(runningBefore).first { isLaunchedHost($0) }
  if let launched { finish("\(launched)") }
}
search.resume()
dispatchMain()
