import Foundation
import OrbePaths
import OrbeTerminalWire

struct HostExecutable: Sendable {
  let path: String

  var identity: String? { ExecutableIdentity.of(URL(fileURLWithPath: path)) }

  func start(
    _ launch: TerminalHostLaunch, passing files: [Int32] = [], expecting identity: String? = nil
  ) throws(HostSwap.Failure) -> ChildProcess {
    ChildProcess(try spawn(launch, passing: files, flags: 0, expecting: identity))
  }

  func replaceThisProcess(
    _ launch: TerminalHostLaunch, passing files: [Int32], expecting identity: String
  ) throws(HostSwap.Failure) -> Never {
    _ = try spawn(launch, passing: files, flags: POSIX_SPAWN_SETEXEC, expecting: identity)
    fatalError("POSIX_SPAWN_SETEXEC returned without an error")
  }

  private func spawn(
    _ launch: TerminalHostLaunch, passing files: [Int32], flags: Int32,
    expecting expectedIdentity: String?
  ) throws(HostSwap.Failure) -> pid_t {
    var attributes: posix_spawnattr_t?
    var actions: posix_spawn_file_actions_t?
    posix_spawnattr_init(&attributes)
    posix_spawn_file_actions_init(&actions)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    posix_spawnattr_setflags(
      &attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | flags))
    // キューを動かすスレッドは SIGTERM や SIGALRM をブロックしていて、そのままだと、起動した側でも届かない。
    var unblocked = sigset_t()
    sigemptyset(&unblocked)
    posix_spawnattr_setsigmask(&attributes, &unblocked)
    for file in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
      posix_spawn_file_actions_addinherit_np(&actions, file)
    }
    // FD_CLOEXEC が付いたままだと、POSIX_SPAWN_SETEXEC での引き継ぎは EBADF で失敗する。
    let descriptorFlags = files.map { fcntl($0, F_GETFD) }
    defer { zip(files, descriptorFlags).forEach { _ = fcntl($0, F_SETFD, $1) } }
    for file in files {
      _ = fcntl(file, F_SETFD, 0)
      posix_spawn_file_actions_addinherit_np(&actions, file)
    }
    let arguments = ([path] + launch.arguments).map { strdup($0) } + [nil]
    defer { arguments.forEach { free($0) } }
    var pid: pid_t = 0
    // 確かめてから起動するまでに置き換わると、試していない版が動く。間に、ほかの処理を挟まない。
    if let expectedIdentity, identity != expectedIdentity {
      throw HostSwap.Failure("the executable changed during the trial")
    }
    let failure = posix_spawn(&pid, path, &actions, &attributes, arguments, environ)
    guard failure == 0 else {
      throw HostSwap.Failure("spawn \(path): \(String(cString: strerror(failure)))")
    }
    return pid
  }
}

final class ChildProcess {
  private static let pollInterval: useconds_t = 1_000

  private let pid: pid_t
  private var status: Int32?

  init(_ pid: pid_t) {
    self.pid = pid
  }

  deinit {
    kill()
  }

  var exitStatus: Int32? {
    var status: Int32 = 0
    if self.status == nil, waitpid(pid, &status, WNOHANG) == pid { self.status = status }
    return self.status
  }

  func waitForExit(until deadline: DispatchTime) -> Int32? {
    while exitStatus == nil, .now() < deadline { usleep(Self.pollInterval) }
    return exitStatus
  }

  // 書き込み側を受け継いだ孫が残ると、読み終わりは来ない。子が終わるまでに書いた分だけを読む。
  func outputUntilExit(
    _ output: FileHandle, upTo limit: Int, until deadline: DispatchTime
  ) throws(HostSwap.Failure) -> (status: Int32, output: Data)? {
    _ = fcntl(output.fileDescriptor, F_SETFL, O_NONBLOCK)
    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let status = exitStatus
      while true {
        let count = read(output.fileDescriptor, &buffer, buffer.count)
        guard count > 0 else { break }
        received += buffer.prefix(count)
        guard received.count <= limit else { throw HostSwap.Failure("the output is too long") }
      }
      if let status { return (status, received) }
      guard .now() < deadline else { return nil }
      usleep(Self.pollInterval)
    }
  }

  func kill() {
    guard exitStatus == nil else { return }
    Darwin.kill(pid, SIGKILL)
    var status: Int32 = 0
    waitpid(pid, &status, 0)
    self.status = status
  }
}
