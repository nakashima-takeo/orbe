import Darwin

extension BackgroundProcess {
  /// 子は専用のグループで起こし、fd を漏らさず、Orbe から継ぐシグナルの扱いを素に戻す。
  static func configure(_ attr: inout posix_spawnattr_t?, isSuspended: Bool) {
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

  static func close(_ pipes: (read: Int32, write: Int32)...) {
    for pipe in pipes {
      Darwin.close(pipe.read)
      Darwin.close(pipe.write)
    }
  }
}
