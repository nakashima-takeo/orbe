import Foundation

extension BackgroundProcess {
  /// 子を起こす。返す `rc` は、成功なら 0、失敗なら errno。`stdin` が nil なら、標準入力は空にする。
  static func spawn(
    _ spec: Spec, isSuspended: Bool, stdin: Int32?, stdout: Int32, stderr: Int32
  ) -> (pid: pid_t, rc: Int32) {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    if let stdin {
      posix_spawn_file_actions_adddup2(&actions, stdin, 0)
    } else {
      posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    }
    posix_spawn_file_actions_adddup2(&actions, stdout, 1)
    posix_spawn_file_actions_adddup2(&actions, stderr, 2)
    posix_spawn_file_actions_addchdir_np(&actions, spec.directory)

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    configure(&attr, isSuspended: isSuspended)

    let argv = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
    let envp = spec.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, spec.executable, &actions, &attr, argv, envp)
    return (pid, rc)
  }

  /// 子は専用のグループで起こし、fd を漏らさず、Orbe から継ぐシグナルの扱いを素に戻す。
  private static func configure(_ attr: inout posix_spawnattr_t?, isSuspended: Bool) {
    // CLOEXEC_DEFAULT: Orbe が持つソケット・pty・他の実行の pipe を子に漏らさない（file actions で dup2 した 0〜2 だけが渡る）。
    posix_spawnattr_setflags(
      &attr,
      Int16(
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
          | POSIX_SPAWN_SETSIGMASK | (isSuspended ? POSIX_SPAWN_START_SUSPENDED : 0)))
    posix_spawnattr_setpgroup(&attr, 0)
    // Orbe は SIGPIPE を無視している。無視は exec を越えて継がれるので、子では既定に戻す。
    var defaults = sigset_t()
    sigemptyset(&defaults)
    sigaddset(&defaults, SIGPIPE)
    posix_spawnattr_setsigdefault(&attr, &defaults)
    // シグナルマスクも exec を越えて継がれる。起こすのは GCD のワーカーで、そのマスクを継ぐと SIGTERM が届かない。
    var unblocked = sigset_t()
    sigemptyset(&unblocked)
    posix_spawnattr_setsigmask(&attr, &unblocked)
  }

  static func makePipe() -> (read: Int32, write: Int32)? {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return nil }
    // 他の起こし口（CLOEXEC_DEFAULT を付けないもの）が同時に起こした子へ継がれると、EOF が来なくなる。
    for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    return (fds[0], fds[1])
  }

  /// `data` を書き終えるか、読む側が閉じるまで書き、`fd` を閉じる。返す観測を取り消すと、書くのをやめて閉じる。
  static func write(
    _ data: Data, to fd: Int32, on queue: DispatchQueue
  ) -> DispatchSourceProtocol {
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    var remaining = data
    let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [unowned source] in
      while !remaining.isEmpty {
        let count = remaining.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if count > 0 {
          remaining.removeFirst(count)
          continue
        }
        if count < 0, errno == EINTR { continue }
        if count < 0, errno == EAGAIN { return }
        break
      }
      source.cancel()
    }
    source.setCancelHandler { Darwin.close(fd) }
    source.resume()
    return source
  }

  static func close(_ pipes: (read: Int32, write: Int32)...) {
    for pipe in pipes {
      Darwin.close(pipe.read)
      Darwin.close(pipe.write)
    }
  }
}
