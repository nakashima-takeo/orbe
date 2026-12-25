import Foundation

final class BackgroundProcess {
  private static let reapGrace: TimeInterval = 1
  private static let pollInterval: TimeInterval = 0.02

  private let spec: Spec
  private let clock: TimerClock
  private let queue = DispatchQueue(label: "dev.orbe.background.process")

  private var pid: pid_t = 0
  private var launched = false
  private var isSuspended = false
  private var stopRequested = false
  private var leaderExited = false
  private var drainEnded = false
  private var isOutputCutOff = false
  private var isEndingGroup = false
  private var gaveUpGroup = false
  private var finished = false
  private var stopReason: Ending?
  private var completion: ((Outcome) -> Void)?
  private var recorder: ProcessGroupRecorder?

  private var stdoutCaptured = Captured()
  private var stderrCaptured = Captured()
  private var stdoutAtLeaderExit: Captured?
  private var stdoutPipe: Int32 = -1
  private var stderrPipe: Int32 = -1
  private var stdoutEOF = false
  private var stderrEOF = false

  private var cancelLimits: [Limit: @Sendable () -> Void] = [:]
  private var elapsedDeadline: TimerClock.Instant?
  private var lastOutput: TimerClock.Instant
  private var sources: [DispatchSourceProtocol] = []

  init(_ spec: Spec, clock: TimerClock = .uptime) {
    self.spec = spec
    self.clock = clock
    lastOutput = clock.now()
  }

  func start(_ completion: @escaping (Outcome) -> Void) {
    start(isSuspended: false, completion) { [self] in armLimits() }
  }

  func startSuspended(
    record: @escaping (pid_t) -> ProcessGroupRecord, onLaunch: @escaping (pid_t) -> Void,
    _ completion: @escaping (Outcome) -> Void
  ) {
    start(isSuspended: true, completion) { [self] in
      do throws(POSIXError) {
        recorder = try ProcessGroupRecorder(record(pid), queue: queue, clock: clock)
        onLaunch(pid)
      } catch { terminate(.launchFailed(error.code.rawValue)) }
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

  func resume() {
    queue.async { [self] in
      guard isSuspended, stopReason == nil, !leaderExited else { return }
      isSuspended = false
      kill(pid, SIGCONT)
      armLimits()
    }
  }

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

  private func complete(_ ending: Ending, leaderExit: LeaderExit? = nil) {
    let completion = self.completion
    self.completion = nil
    completion?(
      Outcome(
        ending: ending, stdout: stdoutCaptured, stderr: stderrCaptured,
        isOutputCutOff: isOutputCutOff, leaderExit: leaderExit))
  }

  func stop() {
    queue.async { [self] in requestStop() }
  }

  func stopSignalSync() {
    queue.sync { requestStop() }
  }

  private func requestStop() {
    guard launched else {
      stopRequested = true
      return
    }
    terminate(.stopped)
  }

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

    let (child, rc) = Self.spawn(
      spec, isSuspended: isSuspended, stdin: input?.read, stdout: out.write, stderr: err.write)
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
    (stdoutPipe, stderrPipe) = (out.read, err.read)
    read(out.read, isStdout: true)
    read(err.read, isStdout: false)
    if let input, let data = spec.stdin {
      sources.append(Self.write(data, to: input.write, on: queue))
    }
    return nil
  }

  private func watchExit() {
    let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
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
      guard receiveAvailable(fd, isStdout: isStdout) else { return }
      source.cancel()
      noteEOF(isStdout: isStdout)
    }
    source.setCancelHandler { Darwin.close(fd) }
    sources.append(source)
    source.resume()
  }

  private func receiveAvailable(_ fd: Int32, isStdout: Bool) -> Bool {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count > 0 {
        receive(Data(buffer[0..<count]), isStdout: isStdout)
      } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
        return true
      } else if errno == EAGAIN {
        return false
      }
    }
  }

  private func receiveRest() -> Bool {
    if !stdoutEOF { stdoutEOF = receiveAvailable(stdoutPipe, isStdout: true) }
    if !stderrEOF { stderrEOF = receiveAvailable(stderrPipe, isStdout: false) }
    return stdoutEOF && stderrEOF
  }

  private func receive(_ data: Data, isStdout: Bool) {
    lastOutput = clock.now()
    if isStdout {
      capture(data, into: &stdoutCaptured, spec.stdout)
    } else {
      capture(data, into: &stderrCaptured, spec.stderr)
    }
  }

  func readCaptured(_ body: @escaping (Captured, Captured) -> Void) {
    queue.async { [self] in body(stdoutCaptured, stderrCaptured) }
  }

  private func noteEOF(isStdout: Bool) {
    if isStdout {
      stdoutEOF = true
    } else {
      stderrEOF = true
    }
    finishIfEnded()
  }

  private func armLimits() {
    lastOutput = clock.now()
    let deadline = clock.now() + spec.elapsedLimit
    elapsedDeadline = deadline
    cancelLimits[.elapsed] = clock.schedule(deadline, queue) { [unowned self] in
      terminate(.limited(.elapsed))
    }
    if let limit = spec.idleLimit { armIdleLimit(limit) }
  }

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

  func terminate(_ reason: Ending) {
    guard !finished, stopReason == nil else { return }
    disarmLimits()
    if reason == .stopped, leaderExited {
      endDrain()
    } else {
      stopReason = reason
      drainEnded = true
    }
    endGroup()
    queue.async { [self] in finishIfEnded() }
  }

  private func endGroup() {
    guard !isEndingGroup else { return }
    isEndingGroup = true
    signalGroup(SIGTERM)
    _ = clock.schedule(clock.now() + spec.grace.kill, queue) { [self] in
      guard !finished else { return }
      signalGroup(SIGKILL)
      _ = clock.schedule(clock.now() + Self.reapGrace, queue) { [self] in
        gaveUpGroup = true
        finishIfEnded()
      }
    }
  }

  private func signalGroup(_ signal: Int32) {
    recorder?.update()
    killpg(pid, signal)
  }

  private func noteLeaderExit() {
    leaderExited = true
    _ = receiveRest()
    if stopReason == nil { stdoutAtLeaderExit = stdoutCaptured }
    disarmLimits()
    recorder?.update()
    if !drainEnded, !(stdoutEOF && stderrEOF) {
      _ = clock.schedule(drainDeadline, queue) { [self] in
        endDrain()
        finishIfEnded()
      }
    }
    finishIfEnded()
  }

  private var drainDeadline: TimerClock.Instant {
    let now = clock.now()
    let longest = now + spec.grace.drain
    guard let elapsedDeadline else { return longest }
    return min(longest, max(elapsedDeadline, now + Grace().drain))
  }

  private func endDrain() {
    guard !drainEnded else { return }
    drainEnded = true
    isOutputCutOff = !receiveRest()
  }

  private func finishIfEnded() {
    guard !finished, leaderExited, drainEnded || (stdoutEOF && stderrEOF) else { return }
    let isEmpty = LeftoverProcessGroup.members(of: pid).allSatisfy { $0 == pid }
    guard !isEmpty, !gaveUpGroup else { return finish() }
    recorder?.update()
    endGroup()
    queue.asyncAfter(deadline: .now() + Self.pollInterval) { [self] in finishIfEnded() }
  }

  private func finish() {
    _ = receiveRest()
    finished = true
    recorder?.end()
    for source in sources where !source.isCancelled { source.cancel() }
    var status: Int32 = 0
    let reaped = waitpid(pid, &status, 0) == pid
    let leaderEnding = reaped ? Ending(waitStatus: status) : .exited(-1)
    complete(
      stopReason ?? leaderEnding,
      leaderExit: stdoutAtLeaderExit.map { LeaderExit(ending: leaderEnding, stdout: $0) })
  }
}
