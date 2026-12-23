import Foundation

/// 裏の 1 回。子を専用のプロセスグループで起こし、経過時間・無出力の時間・出力量の上限で打ち切り、グループごと片付けてから返る。
///
/// 実行の寿命＝グループの寿命。リーダーの終了は回収せずに観測し（`DispatchSource`）、グループへ SIGTERM を送って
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

  private var pid: pid_t = 0
  private var launched = false
  private var isSuspended = false
  private var stopRequested = false
  private var leaderExited = false
  private var finished = false
  private var stopReason: Ending?
  private var completion: ((Outcome) -> Void)?

  private var stdoutCaptured = Captured()
  private var stderrCaptured = Captured()
  private var stdoutEOF = false
  private var stderrEOF = false

  private var cancelLimits: [Limit: @Sendable () -> Void] = [:]
  private var lastOutput: TimerClock.Instant
  private var sources: [DispatchSourceProtocol] = []

  init(_ spec: Spec, clock: TimerClock = .uptime) {
    self.spec = spec
    self.clock = clock
    lastOutput = clock.now()
  }

  /// 実行を始めて、すぐに返る。終わったら、裏で `completion` を 1 回だけ呼ぶ。終わるまで、自分を保持する。
  /// `run()` と合わせて、1 インスタンスにつき 1 回だけ呼ぶ。
  func start(_ completion: @escaping (Outcome) -> Void) {
    start(isSuspended: false, completion) { [self] in armLimits() }
  }

  /// 一時停止した状態で起動し、子が動き出す前に、裏で `onLaunch` を呼ぶ。`resume()` を呼ぶと動き出し、`stop()` を呼ぶと動かずに終わる。
  /// 経過時間と無出力の上限は、動き出してから数える。起動できなければ、`onLaunch` は呼ばない。ほかは `start` と同じ。
  func startSuspended(
    onLaunch: @escaping (ProcessGroupRecord) -> Void, _ completion: @escaping (Outcome) -> Void
  ) {
    start(isSuspended: true, completion) { [self] in
      guard let record = ProcessGroupRecord(leader: pid) else {
        return terminate(.launchFailed(ESRCH))
      }
      onLaunch(record)
    }
  }

  private func start(
    isSuspended: Bool, _ completion: @escaping (Outcome) -> Void,
    onLaunch: @escaping () -> Void
  ) {
    queue.async { [self] in
      self.completion = completion
      self.isSuspended = isSuspended
      if stopRequested {
        complete(.stopped)
      } else if let errno = launch() {
        complete(.launchFailed(errno))
      } else {
        onLaunch()
      }
    }
  }

  /// `startSuspended` で起動した子を動かす。
  func resume() {
    queue.async { [self] in
      guard isSuspended, stopReason == nil, !leaderExited else { return }
      isSuspended = false
      kill(pid, SIGCONT)
      armLimits()
    }
  }

  /// 実行して終わりまで待つ。呼び出し元スレッドを塞ぐので、裏のスレッドから呼ぶ。1 インスタンスにつき 1 回だけ。
  func run() -> Outcome {
    let done = DispatchSemaphore(value: 0)
    var result: Outcome?
    start { outcome in
      result = outcome
      done.signal()
    }
    done.wait()
    guard let result else { preconditionFailure("終わりは、結果と一緒に届く") }
    return result
  }

  private func complete(_ ending: Ending) {
    let completion = self.completion
    self.completion = nil
    completion?(Outcome(ending: ending, stdout: stdoutCaptured, stderr: stderrCaptured))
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
    Self.configure(&attr, isSuspended: isSuspended)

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
    watchExit()
    read(out.read, isStdout: true)
    read(err.read, isStdout: false)
    if let input, let data = spec.stdin { write(data, to: input.write) }
    return nil
  }

  /// リーダーの終了を、回収せずに観測する。既に終わっていても届く。
  private func watchExit() {
    let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
    // 取り消すとハンドラごと解放される。それまでの間、`start` の呼び出し元が手放した自分を保持する。
    source.setEventHandler { [self, unowned source] in
      source.cancel()
      noteLeaderExit()
    }
    sources.append(source)
    source.resume()
  }

  private func read(_ fd: Int32, isStdout: Bool) {
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [unowned self, unowned source] in
      var buffer = [UInt8](repeating: 0, count: 64 * 1024)
      while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count > 0 {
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
    lastOutput = clock.now()
    if isStdout {
      capture(data, into: &stdoutCaptured, spec.stdout)
    } else {
      capture(data, into: &stderrCaptured, spec.stderr)
    }
  }

  private func noteEOF(isStdout: Bool) {
    if isStdout {
      stdoutEOF = true
    } else {
      stderrEOF = true
    }
    if leaderExited, stdoutEOF, stderrEOF { finish() }
  }

  // MARK: - 上限と停止

  private func armLimits() {
    lastOutput = clock.now()
    if let limit = spec.elapsedLimit {
      cancelLimits[.elapsed] = clock.schedule(clock.now() + limit, queue) { [unowned self] in
        terminate(.limited(.elapsed))
      }
    }
    if let limit = spec.idleLimit { armIdleLimit(limit) }
  }

  /// 出力が届くたびに予約し直すと、出力の多い子で予約ばかりになる。期限が来てから、最後の出力の時刻を調べる。
  private func armIdleLimit(_ limit: TimeInterval) {
    cancelLimits[.idle] = clock.schedule(lastOutput + limit, queue) { [unowned self] in
      if clock.now() < lastOutput + limit {
        armIdleLimit(limit)
      } else {
        terminate(.limited(.idle))
      }
    }
  }

  private func disarmLimits() {
    for cancel in cancelLimits.values { cancel() }
    cancelLimits = [:]
  }

  private func terminate(_ reason: Ending) {
    guard !finished, stopReason == nil else { return }
    stopReason = reason
    disarmLimits()
    killpg(pid, SIGTERM)
    _ = clock.schedule(clock.now() + Self.killGrace, queue) { [self] in
      if !finished, !leaderExited { killpg(pid, SIGKILL) }
    }
  }

  private func noteLeaderExit() {
    leaderExited = true
    disarmLimits()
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
    complete(stopReason ?? (reaped ? Self.ending(fromWaitStatus: status) : .exited(-1)))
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
