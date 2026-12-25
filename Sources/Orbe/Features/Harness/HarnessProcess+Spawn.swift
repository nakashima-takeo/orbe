import Darwin
import Foundation

extension HarnessProcess {
  struct Timing: Equatable, Sendable {
    let killGrace: TimeInterval
    let drainGrace: TimeInterval
    let exitWaitGrace: TimeInterval

    static let `default` = Timing(killGrace: 3.0, drainGrace: 1.0, exitWaitGrace: 3.0)

    init(
      killGrace: TimeInterval = 3.0,
      drainGrace: TimeInterval = 1.0,
      exitWaitGrace: TimeInterval = 3.0
    ) {
      self.killGrace = killGrace
      self.drainGrace = drainGrace
      self.exitWaitGrace = exitWaitGrace
    }
  }

  enum TerminationCause: Equatable, Sendable {
    case requested
    case stdoutEOFTimedOut
    case stdinBroken(Int32)
    case stdoutLineLimitExceeded
    case stdinBufferLimitExceeded

    var label: String {
      switch self {
      case .requested: "停止要求"
      case .stdoutEOFTimedOut: "stdout 終了後の待機超過"
      case .stdinBroken(let code): "stdin 書込失敗（\(String(cString: strerror(code)))）"
      case .stdoutLineLimitExceeded: "stdout 行長上限超過"
      case .stdinBufferLimitExceeded: "stdin 出力滞留上限超過"
      }
    }
  }

  struct LaunchSpec {
    let executable: String
    let arguments: [String]
    let cwd: String
    let environment: [String: String]?
    let timing: Timing
    /// 一時停止した状態で起動する。`resume` を呼ぶまで動かない。
    var isSuspended = false
    /// 子プロセスの環境に足す環境変数。
    var addedEnvironment: [String: String] = [:]

    /// 子プロセスに渡す環境。`environment` に `addedEnvironment` だけを足す。`environment` が `nil` なら、Orbe のマーカーとエージェント
    /// セッションのマーカーを外した自プロセスの環境を使う。
    var childEnvironment: [String: String] {
      (environment ?? sanitizedEnvironment(from: nil)).merging(addedEnvironment) { $1 }
    }
  }

  struct SpawnedChild {
    let pid: pid_t
    let stdinFD: Int32
    let stdoutFD: Int32
    let stderrFD: Int32
  }

  static func sanitizedEnvironment(from base: [String: String]?) -> [String: String] {
    var env = base ?? ProcessInfo.processInfo.environment
    for key in OrbeRuntimeEnv.markerNames + OrbeRuntimeEnv.inheritedSessionMarkers {
      env.removeValue(forKey: key)
    }
    return env
  }

  static func resolveExecutable(_ executable: String, path: String?) -> String? {
    guard !executable.isEmpty else { return nil }
    if executable.contains("/") {
      return executable.hasPrefix("/") ? executable : nil
    }
    return path.flatMap { ShellPATH.executable(named: executable, in: $0) }
  }

  static func decodeUTF8Tail(_ data: Data) -> String {
    guard !data.isEmpty else { return "" }
    var start = data.startIndex
    while start < data.endIndex, (data[start] & 0xC0) == 0x80 {
      start = data.index(after: start)
    }
    // 不正 UTF-8 バイト列を含む stderr でも読める部分を置換文字付きで残す。
    // swiftlint:disable:next optional_data_string_conversion
    return String(decoding: data[start..<data.endIndex], as: UTF8.self)
  }

  static func reapChild(_ pid: pid_t) -> (exitCode: Int32?, signal: Int32?) {
    var status: Int32 = 0
    var reaped: pid_t = -1
    repeat {
      reaped = waitpid(pid, &status, 0)
    } while reaped == -1 && errno == EINTR
    guard reaped == pid else { return (nil, nil) }
    let rawSig = status & 0x7f
    return rawSig == 0 ? (((status >> 8) & 0xff), nil) : (nil, rawSig)
  }

  static func spawnChild(
    resolvedExecutable: String,
    spec: LaunchSpec,
    environment: [String: String]
  ) throws -> SpawnedChild {
    guard let stdinPipe = makePipe() else {
      throw HarnessACPError.spawnFailed(executable: spec.executable, errno: errno)
    }
    guard let stdoutPipe = makePipe() else {
      let err = errno
      closePipe(stdinPipe)
      throw HarnessACPError.spawnFailed(executable: spec.executable, errno: err)
    }
    guard let stderrPipe = makePipe() else {
      let err = errno
      closePipe(stdinPipe)
      closePipe(stdoutPipe)
      throw HarnessACPError.spawnFailed(executable: spec.executable, errno: err)
    }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, stdinPipe.read, 0)
    posix_spawn_file_actions_adddup2(&actions, stdoutPipe.write, 1)
    posix_spawn_file_actions_adddup2(&actions, stderrPipe.write, 2)
    posix_spawn_file_actions_addchdir_np(&actions, spec.cwd)

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    configureSpawnAttr(&attr, isSuspended: spec.isSuspended)

    let argv = ([resolvedExecutable] + spec.arguments).map { strdup($0) } + [nil]
    let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }

    var child: pid_t = 0
    let rc = posix_spawn(&child, resolvedExecutable, &actions, &attr, argv, envp)
    Darwin.close(stdinPipe.read)
    Darwin.close(stdoutPipe.write)
    Darwin.close(stderrPipe.write)
    guard rc == 0 else {
      Darwin.close(stdinPipe.write)
      Darwin.close(stdoutPipe.read)
      Darwin.close(stderrPipe.read)
      throw HarnessACPError.spawnFailed(executable: spec.executable, errno: rc)
    }
    configureParentFD(stdinPipe.write, noSigPipe: true)
    configureParentFD(stdoutPipe.read, noSigPipe: false)
    configureParentFD(stderrPipe.read, noSigPipe: false)
    return SpawnedChild(
      pid: child,
      stdinFD: stdinPipe.write,
      stdoutFD: stdoutPipe.read,
      stderrFD: stderrPipe.read
    )
  }

  private static func configureSpawnAttr(
    _ attr: inout posix_spawnattr_t?, isSuspended: Bool
  ) {
    posix_spawnattr_setflags(
      &attr,
      Int16(
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
          | POSIX_SPAWN_SETSIGMASK | (isSuspended ? POSIX_SPAWN_START_SUSPENDED : 0)
      )
    )
    posix_spawnattr_setpgroup(&attr, 0)
    var defaults = sigset_t()
    sigemptyset(&defaults)
    sigaddset(&defaults, SIGPIPE)
    posix_spawnattr_setsigdefault(&attr, &defaults)
    var unblocked = sigset_t()
    sigemptyset(&unblocked)
    posix_spawnattr_setsigmask(&attr, &unblocked)
  }

  private static func configureParentFD(_ fd: Int32, noSigPipe: Bool) {
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    if noSigPipe { _ = fcntl(fd, F_SETNOSIGPIPE, 1) }
  }

  private static func makePipe() -> (read: Int32, write: Int32)? {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return nil }
    for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    return (fds[0], fds[1])
  }

  private static func closePipe(_ pipe: (read: Int32, write: Int32)) {
    Darwin.close(pipe.read)
    Darwin.close(pipe.write)
  }
}
