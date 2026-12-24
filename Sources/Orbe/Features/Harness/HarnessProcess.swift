import Darwin
import Foundation

/// 独立プロセスグループで動作する双方向 NDJSON 子プロセス。
/// リーダーは `Finished` の `waitpid` まで回収せず、`pgid` 再利用による誤シグナルを防ぐ。
final class HarnessProcess: @unchecked Sendable {
  private enum State {
    case running
    case waitingExit
    case terminating
    case leaderExited
    case finished
  }

  static let maxLineBytes = 32 << 20
  static let maxStdinBufferBytes = 32 << 20
  static let maxStderrTailBytes = 2_000
  private static let readChunkBytes = 64 * 1024
  private static let maxReadChunksPerCallback = 4

  let pid: pid_t
  private let queue: DispatchQueue
  private let timing: Timing
  private let clock: TimerClock
  private var onLine: ((Data) -> Void)?
  private var onExit: ((HarnessACPExitReason) -> Void)?

  private var state: State = .running
  private var isSuspended: Bool
  private var terminationCause: TerminationCause?
  private var stdoutEOF = false
  private var stderrEOF = false

  private var stdinFD: Int32
  private var stdoutFD: Int32
  private var stderrFD: Int32
  private var stdinClosed = false
  private var stdinWriteSource: DispatchSourceWrite?
  private var stdinWriteSourceActive = false
  private var stdinBuffer = Data()
  private var stdinStart = 0

  private var stdoutSource: DispatchSourceRead?
  private var stderrSource: DispatchSourceRead?
  private var exitSource: DispatchSourceProcess?
  private var exitWaitTimer: (@Sendable () -> Void)?
  private var killGraceTimer: (@Sendable () -> Void)?
  private var drainGraceTimer: (@Sendable () -> Void)?
  private var terminationWaiters: [CheckedContinuation<Void, Never>] = []
  private var framer = LineFramer(maxLineBytes: maxLineBytes)
  private var stderrTail = Data()
  private var recorder: ProcessGroupRecorder?

  private init(
    spawned: SpawnedChild, isSuspended: Bool, queue: DispatchQueue, timing: Timing,
    clock: TimerClock
  ) {
    self.isSuspended = isSuspended
    self.pid = spawned.pid
    self.stdinFD = spawned.stdinFD
    self.stdoutFD = spawned.stdoutFD
    self.stderrFD = spawned.stderrFD
    self.queue = queue
    self.timing = timing
    self.clock = clock
  }

  static func launch(
    _ spec: LaunchSpec,
    queue: DispatchQueue,
    clock: TimerClock = .uptime
  ) throws -> HarnessProcess {
    let env = sanitizedEnvironment(from: spec.environment)
    guard let resolved = resolveExecutable(spec.executable, path: env["PATH"]) else {
      throw HarnessACPError.executableNotFound(spec.executable)
    }
    let spawned = try spawnChild(resolvedExecutable: resolved, spec: spec, environment: env)
    return HarnessProcess(
      spawned: spawned, isSuspended: spec.isSuspended, queue: queue, timing: spec.timing,
      clock: clock)
  }

  func start(
    onLine: @escaping (Data) -> Void,
    onExit: @escaping (HarnessACPExitReason) -> Void
  ) {
    queue.async { [self] in
      self.onLine = onLine
      self.onExit = onExit
      let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
      exit.setEventHandler { [self] in handleLeaderExit() }
      exitSource = exit
      exit.resume()

      let outFD = stdoutFD
      stdoutFD = -1
      stdoutSource = makeReadSource(fd: outFD) { [self] in readStdout(fd: outFD) }
      let errFD = stderrFD
      stderrFD = -1
      stderrSource = makeReadSource(fd: errFD) { [self] in readStderr(fd: errFD) }

      var info = siginfo_t()
      let rc = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT | WNOHANG)
      // macOS は、`WEXITED` だけを求めても、一時停止している子を返す。
      if rc == 0, info.si_pid == pid, info.si_code != CLD_STOPPED { handleLeaderExit() }
    }
  }

  /// グループの記録を作り、リーダーを回収するまで更新し続ける。一時停止した状態で起動した子を動かす前に呼ぶ。
  func startRecording(in record: ProcessGroupRecord) throws {
    try queue.sync {
      guard state != .finished else { throw HarnessACPError.connectionClosed }
      recorder = try ProcessGroupRecorder(record, queue: queue, clock: clock)
    }
  }

  /// 一時停止した状態で起動した子を動かす。止め始めた後は動かさない。
  func resume() {
    queue.async { [self] in
      guard isSuspended, state == .running else { return }
      isSuspended = false
      kill(pid, SIGCONT)
    }
  }

  @discardableResult
  func write(_ data: Data) -> Bool {
    dispatchPrecondition(condition: .onQueue(queue))
    guard !stdinClosed, state == .running || state == .waitingExit else { return false }
    if stdinBuffer.count - stdinStart + data.count > Self.maxStdinBufferBytes {
      closeStdin()
      beginTerminate(cause: .stdinBufferLimitExceeded)
      return false
    }
    stdinBuffer.append(data)
    flushStdin()
    return !stdinClosed
  }

  /// 終了安全網用の同期 `SIGTERM`。`queue` 内で状態検査してから `killpg` する。
  func terminateSignalSync(cause: TerminationCause) {
    queue.sync { [self] in beginTerminate(cause: cause) }
  }

  func terminate(cause: TerminationCause) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async { [self] in
        if state == .finished {
          continuation.resume()
          return
        }
        terminationWaiters.append(continuation)
        beginTerminate(cause: cause)
      }
    }
  }

  private func makeReadSource(fd: Int32, handler: @escaping () -> Void) -> DispatchSourceRead {
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler(handler: handler)
    source.setCancelHandler { Darwin.close(fd) }
    source.resume()
    return source
  }

  private func recordCause(_ cause: TerminationCause) {
    if terminationCause == nil { terminationCause = cause }
  }

  private func cancelTimer(_ timer: inout (@Sendable () -> Void)?) {
    timer?()
    timer = nil
  }

  private func scheduleTimer(
    after seconds: TimeInterval,
    body: @escaping () -> Void
  ) -> @Sendable () -> Void {
    clock.schedule(clock.now() + max(0, seconds), queue, body)
  }

  private func enterWaitingExit(timeoutCause: TerminationCause) {
    state = .waitingExit
    cancelTimer(&exitWaitTimer)
    exitWaitTimer = scheduleTimer(after: timing.exitWaitGrace) { [weak self] in
      guard let self, self.state == .waitingExit else { return }
      self.beginTerminate(cause: timeoutCause)
    }
  }

  func beginTerminate(cause: TerminationCause) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard state != .finished else { return }
    recordCause(cause)
    guard state == .running || state == .waitingExit else { return }
    cancelTimer(&exitWaitTimer)
    state = .terminating
    // 一時停止している子は、SIGTERM では終わらない。
    signalGroup(isSuspended ? SIGKILL : SIGTERM)
    killGraceTimer = scheduleTimer(after: timing.killGrace) { [weak self] in
      guard let self, self.state == .terminating else { return }
      self.signalGroup(SIGKILL)
    }
  }

  private func signalGroup(_ signal: Int32) {
    recorder?.update()
    _ = killpg(pid, signal)
  }

  private func handleLeaderExit() {
    guard state != .leaderExited, state != .finished else { return }
    let alreadyTerminating = state == .terminating
    cancelTimer(&exitWaitTimer)
    cancelTimer(&killGraceTimer)
    exitSource?.cancel()
    exitSource = nil
    state = .leaderExited
    if alreadyTerminating { recorder?.update() } else { signalGroup(SIGTERM) }
    if stdoutEOF, stderrEOF {
      finish()
      return
    }
    drainGraceTimer = scheduleTimer(after: timing.drainGrace) { [self] in finish() }
  }

  private func finish() {
    guard state != .finished else { return }
    state = .finished
    cancelTimer(&exitWaitTimer)
    cancelTimer(&killGraceTimer)
    cancelTimer(&drainGraceTimer)
    _ = killpg(pid, SIGKILL)
    closeStdin()
    stdoutSource?.cancel()
    stdoutSource = nil
    stderrSource?.cancel()
    stderrSource = nil
    exitSource?.cancel()
    exitSource = nil
    closeUnownedFD(&stdoutFD)
    closeUnownedFD(&stderrFD)
    framer = LineFramer(maxLineBytes: Self.maxLineBytes)

    recorder?.end()
    let (exitCode, sig) = Self.reapChild(pid)
    let reason = HarnessACPExitReason(
      cause: terminationCause,
      exitCode: exitCode,
      signal: sig,
      stderrTail: Self.decodeUTF8Tail(stderrTail)
    )
    let exitCallback = onExit
    onLine = nil
    onExit = nil
    exitCallback?(reason)
    let waiters = terminationWaiters
    terminationWaiters.removeAll()
    for waiter in waiters { waiter.resume() }
  }

  private func closeUnownedFD(_ fd: inout Int32) {
    if fd >= 0 {
      Darwin.close(fd)
      fd = -1
    }
  }
}

extension HarnessProcess {
  private func readStdout(fd: Int32) {
    var buffer = [UInt8](repeating: 0, count: Self.readChunkBytes)
    var chunks = 0
    while true {
      let n = Darwin.read(fd, &buffer, buffer.count)
      if n > 0 {
        chunks += 1
        switch framer.feed(Data(buffer[0..<n])) {
        case .overflow:
          handleStdoutLineLimitExceeded()
          return
        case .lines(let lines):
          for line in lines {
            if line.count > Self.maxLineBytes {
              handleStdoutLineLimitExceeded()
              return
            }
            onLine?(line)
            if stdoutEOF || state == .finished { return }
          }
        }
        if chunks >= Self.maxReadChunksPerCallback { return }
        continue
      }
      if n < 0, errno == EINTR { continue }
      if n < 0, errno == EAGAIN || errno == EWOULDBLOCK { return }
      stdoutSource?.cancel()
      stdoutSource = nil
      stdoutEOF = true
      if state == .running {
        enterWaitingExit(timeoutCause: .stdoutEOFTimedOut)
      } else if state == .leaderExited, stderrEOF {
        finish()
      }
      return
    }
  }

  private func readStderr(fd: Int32) {
    var buffer = [UInt8](repeating: 0, count: Self.readChunkBytes)
    var chunks = 0
    while true {
      let n = Darwin.read(fd, &buffer, buffer.count)
      if n > 0 {
        chunks += 1
        stderrTail = Data((stderrTail + buffer[0..<n]).suffix(Self.maxStderrTailBytes))
        if chunks >= Self.maxReadChunksPerCallback { return }
        continue
      }
      if n < 0, errno == EINTR { continue }
      if n < 0, errno == EAGAIN || errno == EWOULDBLOCK { return }
      stderrSource?.cancel()
      stderrSource = nil
      stderrEOF = true
      if state == .leaderExited, stdoutEOF { finish() }
      return
    }
  }

  private func handleStdoutLineLimitExceeded() {
    stdoutSource?.cancel()
    stdoutSource = nil
    stdoutEOF = true
    framer = LineFramer(maxLineBytes: Self.maxLineBytes)
    beginTerminate(cause: .stdoutLineLimitExceeded)
  }

  private func flushStdin() {
    while stdinStart < stdinBuffer.count {
      let written = stdinBuffer.withUnsafeBytes { raw -> Int in
        guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
        return Darwin.write(stdinFD, base + stdinStart, stdinBuffer.count - stdinStart)
      }
      if written > 0 {
        stdinStart += written
        continue
      }
      if written < 0, errno == EINTR { continue }
      if written < 0, errno == EAGAIN || errno == EWOULDBLOCK {
        if stdinStart >= stdinBuffer.count - stdinStart {
          stdinBuffer.removeSubrange(stdinBuffer.startIndex..<(stdinBuffer.startIndex + stdinStart))
          stdinStart = 0
        }
        resumeStdinWriteSource()
        return
      }
      let code = written == 0 ? EPIPE : errno
      closeStdin()
      recordCause(.stdinBroken(code))
      if state == .running { enterWaitingExit(timeoutCause: .stdinBroken(code)) }
      return
    }
    stdinBuffer.removeAll(keepingCapacity: false)
    stdinStart = 0
    if stdinWriteSourceActive {
      stdinWriteSource?.suspend()
      stdinWriteSourceActive = false
    }
  }

  private func resumeStdinWriteSource() {
    if stdinWriteSource == nil {
      let fd = stdinFD
      let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
      source.setEventHandler { [weak self] in self?.flushStdin() }
      source.setCancelHandler { Darwin.close(fd) }
      stdinWriteSource = source
    }
    if !stdinWriteSourceActive {
      stdinWriteSource?.resume()
      stdinWriteSourceActive = true
    }
  }

  private func closeStdin() {
    guard !stdinClosed else { return }
    stdinClosed = true
    stdinBuffer.removeAll(keepingCapacity: false)
    stdinStart = 0
    if let source = stdinWriteSource {
      if !stdinWriteSourceActive { source.resume() }
      source.cancel()
      stdinWriteSource = nil
      stdinWriteSourceActive = false
      stdinFD = -1
    } else {
      closeUnownedFD(&stdinFD)
    }
  }
}
