import Foundation

/// 裏の 1 回。子を専用のプロセスグループで起こし、経過時間・無出力（任意）・出力量の上限で打ち切り、グループごと片付けてから返る。
///
/// 実行の寿命＝グループの寿命。リーダーの終了は回収せずに観測し（`waitid` の `WNOWAIT`）、グループへ SIGTERM を送って
/// 背景に残った孫を片付けてから、最後にリーダーを回収する。回収してから `killpg` すると、空いた pgid が再利用されたときに
/// 無関係なグループへシグナルが届くため、この順序は崩さない。打ち切り・停止は SIGTERM → 猶予 → SIGKILL。
///
/// 出力の EOF は無期限には待たない。グループから逃げた孫が pipe の書き込み端を握っていても、リーダーの終了から
/// `drainGrace` で返る。
final class BackgroundProcess {
  /// SIGTERM から SIGKILL までの猶予。
  static let killGrace: TimeInterval = 1
  /// リーダーの終了後、pipe に残った出力を汲み出す猶予。
  static let drainGrace: TimeInterval = 1

  private let spec: Spec
  private let clock: TimerClock
  private let queue = DispatchQueue(label: "dev.orbe.background.process")
  private let done = DispatchSemaphore(value: 0)

  private var pid: pid_t = 0
  private var launched = false
  private var stopRequested = false
  private var leaderExited = false
  private var finished = false
  private var ending: Ending?
  private var stopReason: Ending?

  private var stdoutCaptured = Captured()
  private var stderrCaptured = Captured()
  private var lines: LineSplitter?
  private var stdoutEOF = false
  private var stderrEOF = false

  private var startedAt: TimerClock.Instant
  private var lastActivity: TimerClock.Instant
  private var cancelLimit: (@Sendable () -> Void)?
  private var sources: [DispatchSourceProtocol] = []

  init(_ spec: Spec, clock: TimerClock = .uptime) {
    self.spec = spec
    self.clock = clock
    startedAt = clock.now()
    lastActivity = startedAt
    if case .lines(let maxLength, _) = spec.stdout { lines = LineSplitter(maxLength: maxLength) }
  }

  /// 実行して終わりまで待つ。呼び出し元スレッドを塞ぐので、裏のスレッドから呼ぶ。1 インスタンスにつき 1 回だけ。
  func run() -> Outcome {
    let started = queue.sync { () -> Bool in
      if stopRequested {
        ending = .stopped
        return false
      }
      if let errno = launch() {
        ending = .launchFailed(errno)
        return false
      }
      return true
    }
    if started { done.wait() }
    return queue.sync {
      Outcome(
        ending: ending ?? .stopped, stdout: stdoutCaptured, stderr: stderrCaptured,
        droppedLines: lines?.dropped ?? 0)
    }
  }

  /// 止める（SIGTERM → 猶予 → SIGKILL）。どのスレッドからでも、何度呼んでもよい。起こす前なら起こさない。
  func stop() {
    queue.async { [self] in
      guard launched else {
        stopRequested = true
        return
      }
      terminate(.stopped)
    }
  }

  /// 止める（`stop()` と同じ）が、SIGTERM を送り終えてから返る。終了処理の同期の安全網から呼ぶ。猶予後の SIGKILL と
  /// 回収は待たない。どのスレッドからでも呼べる。起こす前なら起こさない。
  func stopSignalSync() {
    queue.sync {
      guard launched else {
        stopRequested = true
        return
      }
      terminate(.stopped)
    }
  }

  // MARK: - 起こす

  /// 子を起こし、観測を仕掛ける。失敗したら errno を返す。`queue` の上で呼ぶ。
  private func launch() -> Int32? {
    guard let out = Self.makePipe() else { return errno }
    guard let err = Self.makePipe() else {
      let failure = errno
      Self.close(out)
      return failure
    }
    let input = spec.stdin == nil ? nil : Self.makePipe()
    if spec.stdin != nil, input == nil {
      let failure = errno
      Self.close(out, err)
      return failure
    }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    if let input {
      posix_spawn_file_actions_adddup2(&actions, input.read, 0)
    } else {
      posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    }
    posix_spawn_file_actions_adddup2(&actions, out.write, 1)
    posix_spawn_file_actions_adddup2(&actions, err.write, 2)
    posix_spawn_file_actions_addchdir_np(&actions, spec.directory)

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    Self.configure(&attr)

    let argv = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
    let envp = spec.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    var child: pid_t = 0
    let rc = posix_spawn(&child, spec.executable, &actions, &attr, argv, envp)
    Darwin.close(out.write)
    Darwin.close(err.write)
    if let input { Darwin.close(input.read) }
    guard rc == 0 else {
      Darwin.close(out.read)
      Darwin.close(err.read)
      if let input { Darwin.close(input.write) }
      return rc
    }

    pid = child
    launched = true
    startedAt = clock.now()
    lastActivity = startedAt
    watchExit()
    read(out.read, isStdout: true)
    read(err.read, isStdout: false)
    if let input, let data = spec.stdin { write(data, to: input.write) }
    armLimit()
    return nil
  }

  /// 子は専用のグループで起こし、fd を漏らさず、Orbe から継ぐシグナルの扱いを素に戻す。
  private static func configure(_ attr: inout posix_spawnattr_t?) {
    // CLOEXEC_DEFAULT: Orbe が持つソケット・pty・他の実行の pipe を子に漏らさない（file actions で dup2 した 0〜2 だけが渡る）。
    posix_spawnattr_setflags(
      &attr,
      Int16(
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
          | POSIX_SPAWN_SETSIGMASK))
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

  private static func makePipe() -> (read: Int32, write: Int32)? {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return nil }
    // 他の起こし口（CLOEXEC_DEFAULT を付けないもの）が同時に起こした子へ継がれると、EOF が来なくなる。
    for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    return (fds[0], fds[1])
  }

  private static func close(_ pipes: (read: Int32, write: Int32)...) {
    for pipe in pipes {
      Darwin.close(pipe.read)
      Darwin.close(pipe.write)
    }
  }

  /// リーダーの終了を、回収せずに待つ。
  private func watchExit() {
    let child = pid
    DispatchQueue.global(qos: .utility).async { [self] in
      var info = siginfo_t()
      while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
      queue.async { self.noteLeaderExit() }
    }
  }

  private func read(_ fd: Int32, isStdout: Bool) {
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [unowned self, unowned source] in
      var buffer = [UInt8](repeating: 0, count: 64 * 1024)
      while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count > 0 {
          lastActivity = clock.now()
          receive(Data(buffer[0..<count]), isStdout: isStdout)
          continue
        }
        if count < 0, errno == EINTR { continue }
        if count < 0, errno == EAGAIN { return }
        source.cancel()
        noteEOF(isStdout: isStdout)
        return
      }
    }
    source.setCancelHandler { Darwin.close(fd) }
    sources.append(source)
    source.resume()
  }

  private func write(_ data: Data, to fd: Int32) {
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
    sources.append(source)
    source.resume()
  }

  // MARK: - 出力

  private func receive(_ data: Data, isStdout: Bool) {
    guard isStdout else {
      capture(data, into: &stderrCaptured, spec.stderr)
      return
    }
    switch spec.stdout {
    case .collect(let rule): capture(data, into: &stdoutCaptured, rule)
    case .lines: deliverLines { $0.feed(data, onLine: $1) }
    }
  }

  /// 行を受け手へ渡し、受け手が終わり方を返したらそれで打ち切る。
  private func deliverLines(_ body: (inout LineSplitter, (Data) -> Bool) -> Bool) {
    guard case .lines(_, let onLine) = spec.stdout, lines != nil else { return }
    var cut: Ending?
    let proceeds = body(&lines!) { line in
      cut = onLine(line)
      return cut == nil
    }
    if !proceeds, let cut { terminate(cut) }
  }

  private func noteEOF(isStdout: Bool) {
    if isStdout {
      stdoutEOF = true
      deliverLines { $0.finish(onLine: $1) }
    } else {
      stderrEOF = true
    }
    if leaderExited, stdoutEOF, stderrEOF { finish() }
  }

  // MARK: - 上限と停止

  private func armLimit() {
    cancelLimit = clock.schedule(nextLimitDeadline(), queue) { [unowned self] in checkLimits() }
  }

  private func nextLimitDeadline() -> TimerClock.Instant {
    let elapsedDeadline = startedAt + spec.elapsedLimit
    return spec.idleLimit.map { min(elapsedDeadline, lastActivity + $0) } ?? elapsedDeadline
  }

  /// 期限で目覚めたら測り直す。出力が来ていれば無出力の期限は延びている。
  private func checkLimits() {
    let now = clock.now()
    if now >= startedAt + spec.elapsedLimit {
      terminate(.limited(.elapsed))
    } else if let idle = spec.idleLimit, now >= lastActivity + idle {
      terminate(.limited(.idle))
    } else {
      armLimit()
    }
  }

  private func terminate(_ reason: Ending) {
    guard !finished, stopReason == nil else { return }
    stopReason = reason
    cancelLimit?()
    killpg(pid, SIGTERM)
    _ = clock.schedule(clock.now() + Self.killGrace, queue) { [self] in
      if !finished, !leaderExited { killpg(pid, SIGKILL) }
    }
  }

  private func noteLeaderExit() {
    leaderExited = true
    cancelLimit?()
    // 背景に残った孫を片付ける。リーダーは未回収なので、pgid は他へ渡っていない。
    if stopReason == nil { killpg(pid, SIGTERM) }
    if stdoutEOF, stderrEOF {
      finish()
      return
    }
    _ = clock.schedule(clock.now() + Self.drainGrace, queue) { [self] in finish() }
  }

  private func finish() {
    guard !finished else { return }
    finished = true
    killpg(pid, SIGKILL)
    for source in sources where !source.isCancelled { source.cancel() }
    var status: Int32 = 0
    let reaped = waitpid(pid, &status, 0) == pid
    ending = stopReason ?? (reaped ? Self.ending(fromWaitStatus: status) : .exited(-1))
    done.signal()
  }

  static func ending(fromWaitStatus status: Int32) -> Ending {
    let signal = status & 0x7f
    return signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
  }
}

private extension BackgroundProcess {
  func capture(_ data: Data, into captured: inout Captured, _ rule: Capture) {
    let limit = max(0, rule.limit)
    switch rule.retention {
    case .head:
      captureHead(data, into: &captured, limit: limit, overflowStops: rule.overflowStops)
    case .tail:
      captureTail(data, into: &captured, limit: limit, overflowStops: rule.overflowStops)
    }
  }

  func captureHead(
    _ data: Data,
    into captured: inout Captured,
    limit: Int,
    overflowStops: Bool
  ) {
    guard !captured.truncated else { return }
    let room = limit - captured.data.count
    guard data.count > room else {
      captured.data.append(data)
      return
    }
    captured.data.append(data.prefix(max(0, room)))
    captured.truncated = true
    if overflowStops { terminate(.limited(.output)) }
  }

  func captureTail(
    _ data: Data,
    into captured: inout Captured,
    limit: Int,
    overflowStops: Bool
  ) {
    guard !data.isEmpty else { return }
    let overflowed = data.count > limit - captured.data.count
    if limit == 0 {
      captured.data.removeAll(keepingCapacity: false)
    } else if data.count >= limit {
      captured.data = Data(data.suffix(limit))
    } else {
      captured.data.append(data)
      let excess = captured.data.count - limit
      if excess > 0 {
        captured.data.removeSubrange(captured.data.startIndex..<(captured.data.startIndex + excess))
      }
    }
    if overflowed {
      captured.truncated = true
      if overflowStops { terminate(.limited(.output)) }
    }
  }
}
