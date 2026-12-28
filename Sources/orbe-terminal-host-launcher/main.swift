import AppKit

// 端末ホストを LaunchServices から起動し、そのプロセス番号を書き出して終わる。起動できなければ、理由を書き出す。
//
//   orbe-terminal-host-launcher <OrbeTerminalHost.app> <端末ホストの引数>...
//
// 端末ホストは LaunchServices に登録しないので、起動の完了は、端末ホストが先に終わらない限り、約 30 秒たたないと返らない。
// その間は、頼んだプロセスから、ほかのアプリも起動できない。そこで、Orbe とは別のプロセスから頼み、完了を待たずに、
// 動いているプロセスの中から見つける。同じ実行ファイルのプロセスには、別の state ディレクトリの端末ホストと、版の入れ替えの前に
// 試しに起動したものがあるので、渡した引数で見分ける。同じ state ディレクトリの、終わる途中のものは、頼む前の一覧で除く。
let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let configuration = NSWorkspace.OpenConfiguration()
configuration.arguments = Array(CommandLine.arguments.dropFirst(2))
configuration.createsNewApplicationInstance = true
configuration.activates = false
configuration.addsToRecentItems = false
configuration.promptsUserIfNeeded = false

func finish(_ answer: String) -> Never {
  let line = answer.split(whereSeparator: \.isNewline).joined(separator: " ") + "\n"
  FileHandle.standardOutput.write(Data(line.utf8))
  exit(0)
}

func processes(running executable: String?) -> Set<pid_t> {
  var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) * 2)
  let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
  return Set(
    pids.prefix(Int(max(count, 0))).filter { pid in
      var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
      let length = proc_pidpath(pid, &path, UInt32(path.count))
      return String(bytes: path.prefix(Int(length)), encoding: .utf8) == executable
    })
}

// 引数の後ろには環境変数が続くので、引数の数だけを読む。
func arguments(of process: pid_t) -> [String] {
  var name = [CTL_KERN, KERN_PROCARGS2, process]
  var size = 0
  guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [] }
  var bytes = [UInt8](repeating: 0, count: size)
  let header = MemoryLayout<Int32>.size
  guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > header else { return [] }
  let count = bytes.withUnsafeBytes { $0.load(as: Int32.self) }
  var rest = bytes[header..<size].drop { $0 != 0 }.drop { $0 == 0 }
  return (0..<count).map { _ in
    let argument = rest.prefix { $0 != 0 }
    rest = rest.dropFirst(argument.count + 1)
    return String(bytes: argument, encoding: .utf8) ?? ""
  }
}

let executable = try? Bundle(url: app)?.executableURL?
  .resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
let runningBefore = processes(running: executable)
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
  let launched = processes(running: executable).subtracting(runningBefore)
    .first { arguments(of: $0).dropFirst().elementsEqual(configuration.arguments) }
  if let launched { finish("\(launched)") }
}
search.resume()
dispatchMain()
