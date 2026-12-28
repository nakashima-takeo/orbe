import AppKit

// 端末ホストを LaunchServices から起動し、そのプロセス番号を書き出して終わる。起動できなければ、理由を書き出す。
//
//   orbe-terminal-host-launcher <OrbeTerminalHost.app> <端末ホストの引数>...
//
// 端末ホストは LaunchServices に登録しないので、起動の完了は、端末ホストが先に終わらない限り、約 30 秒たたないと返らない。
// その間は、頼んだプロセスから、ほかのアプリも起動できない。そこで、Orbe とは別のプロセスから頼み、完了を待たずに、
// 動いているプロセスの中から見つける。同じ実行ファイルの端末ホストは、別の state ディレクトリでも動いていることがある。
let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let configuration = NSWorkspace.OpenConfiguration()
configuration.arguments = Array(CommandLine.arguments.dropFirst(2))
configuration.createsNewApplicationInstance = true
configuration.activates = false
configuration.addsToRecentItems = false
configuration.promptsUserIfNeeded = false

func finish(_ answer: String, status: Int32) -> Never {
  print(answer)
  exit(status)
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

let executable = try? Bundle(url: app)?.executableURL?
  .resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
let runningBefore = processes(running: executable)
NSWorkspace.shared.openApplication(at: app, configuration: configuration) { host, error in
  let host = host?.processIdentifier ?? -1
  let failure = error?.localizedDescription
  DispatchQueue.main.async {
    if let failure { finish(failure, status: 1) } else { finish("\(host)", status: 0) }
  }
}
let search = DispatchSource.makeTimerSource(queue: .main)
search.schedule(deadline: .now(), repeating: .milliseconds(10))
search.setEventHandler {
  let launched = processes(running: executable).subtracting(runningBefore)
  if let host = launched.first { finish("\(host)", status: 0) }
}
search.resume()
dispatchMain()
