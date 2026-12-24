import Foundation

/// 裏で行う 1 回の実行。子を専用のプロセスグループで起こし、経過時間・無出力の時間・出力量の上限で打ち切り、グループごと片付けてから返る。
///
/// 実行の寿命＝グループの寿命。リーダーの終了は回収せずに観測し（`DispatchSource`）、背景に残った孫を片付けてから、最後に
/// リーダーを回収する。回収してから `killpg` すると、空いた pgid が再利用されたときに無関係なグループへシグナルが届くため、
/// この順序は崩さない。片付けも、打ち切り・停止も、SIGTERM → 猶予 → SIGKILL の順で行い、グループが空になってから返る。
/// SIGKILL でも消えない孫は、猶予の後に諦める。
///
/// リーダーが自分で終わったときは、出力の EOF を待ってから孫を片付ける。リーダーの出力を受け取って書き出す孫（`tee` への
/// プロセス置換など）を、書き終える前に止めないため。pipe の書き込み端を握り続ける孫がいても、待つのは `Grace.drain` まで。
/// 打ち切り・停止の後は、EOF を待たない。グループにいた孫の出力は、グループが空になった時点で、すべて pipe に入っている。
final class BackgroundProcess {
  /// SIGKILL からグループが空になるまでの猶予。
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

  /// 実行を始めて、すぐに返る。終わったら、裏で `completion` を 1 回だけ呼ぶ。終わるまで、自分を保持する。
  /// `run()` と合わせて、1 インスタンスにつき 1 回だけ呼ぶ。
  func start(_ completion: @escaping (Outcome) -> Void) {
    start(isSuspended: false, completion) { [self] in armLimits() }
  }

  /// 一時停止した状態で起動し、子が動き出す前に、裏で `onLaunch` を呼ぶ。`resume()` を呼ぶと動き出し、`stop()` を呼ぶと動かずに終わる。
  /// 経過時間と無出力の上限は、動き出してから数える。起動できなければ、`onLaunch` は呼ばない。グループへシグナルを送るときは、そのとき
  /// グループにいるプロセスを `save` で保存してから送る。ほかは `start` と同じ。
  func startSuspended(
    onLaunch: @escaping (ProcessGroupRecord) -> Void, save: @escaping ProcessGroupRecorder.Save,
    _ completion: @escaping (Outcome) -> Void
  ) {
    start(isSuspended: true, completion) { [self] in
      guard let record = ProcessGroupRecord(leader: pid) else {
        return terminate(.launchFailed(ESRCH))
      }
      recorder = ProcessGroupRecorder(launched: record, queue: queue, save: save)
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
    completion?(
      Outcome(
        ending: ending, stdout: stdoutCaptured, stderr: stderrCaptured,
        isOutputCutOff: isOutputCutOff))
  }

  /// 止める（SIGTERM → 猶予 → SIGKILL）。どのスレッドからでも、何度呼んでもよい。起こす前なら起こさない。
  func stop() {
    queue.async { [self] in requestStop() }
  }

  /// 止める（`stop()` と同じ）が、SIGTERM を送り終えてから返る。終了処理の同期の安全網から呼ぶ。猶予後の SIGKILL と
  /// 回収は待たない。どのスレッドからでも呼べる。起こす前なら起こさない。`startSuspended` で起動した子では、保存を待たずに返るので、
  /// SIGTERM を送り終えていないことがある。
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
      guard receiveAvailable(fd, isStdout: isStdout) else { return }
      source.cancel()
      noteEOF(isStdout: isStdout)
    }
    source.setCancelHandler { Darwin.close(fd) }
    sources.append(source)
    source.resume()
  }

  /// pipe にある分をすべて受け取る。EOF に達したら true。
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

  /// 閉じていない pipe にある分をすべて受け取る。どちらも閉じていれば true。
  private func receiveRest() -> Bool {
    if !stdoutEOF { stdoutEOF = receiveAvailable(stdoutPipe, isStdout: true) }
    if !stderrEOF { stderrEOF = receiveAvailable(stderrPipe, isStdout: false) }
    return stdoutEOF && stderrEOF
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

  /// 今までに受け取った標準出力と標準エラー出力を、裏のスレッドで `body` に渡す。上限で切り詰めている。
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

  // MARK: - 上限と停止

  private func armLimits() {
    lastOutput = clock.now()
    if let limit = spec.elapsedLimit {
      let deadline = clock.now() + limit
      elapsedDeadline = deadline
      cancelLimits[.elapsed] = clock.schedule(deadline, queue) { [unowned self] in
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

  func terminate(_ reason: Ending) {
    guard !finished, stopReason == nil else { return }
    disarmLimits()
    if reason == .stopped, leaderExited {
      // リーダーが自分で終わった後に止めても、終わり方は変わらない。残りの片付けだけを急ぐ。
      endDrain()
    } else {
      stopReason = reason
      drainEnded = true
    }
    endGroup()
    // 出力を受け取っている途中からも呼ばれるので、残りの出力を読む `finish` へ、ここから直接は進まない。
    queue.async { [self] in finishIfEnded() }
  }

  /// グループへ SIGTERM を送り、猶予の後も残っていれば SIGKILL を送る。
  private func endGroup() {
    guard !isEndingGroup else { return }
    isEndingGroup = true
    signalGroup(SIGTERM) { [self] in
      recorder?.follow()
      _ = clock.schedule(clock.now() + spec.grace.kill, queue) { [self] in
        signalGroup(SIGKILL) { [self] in
          // SIGKILL でも消えないもの（カーネルの中で止まっているものなど）を、無期限には待たない。
          _ = clock.schedule(clock.now() + Self.reapGrace, queue) { [self] in
            gaveUpGroup = true
            finishIfEnded()
          }
        }
      }
    }
  }

  /// グループへシグナルを送ってから、`body` を行う。リーダーは未回収なので、pgid は他へ渡っていない。
  private func signalGroup(_ signal: Int32, then body: @escaping () -> Void) {
    let send = { [self] in
      // 保存や猶予を待つ間に、グループが空になり、リーダーを回収していることがある。
      guard !finished else { return }
      killpg(pid, signal)
      body()
    }
    if let recorder { recorder.saveMembers(then: send) } else { send() }
  }

  private func noteLeaderExit() {
    leaderExited = true
    disarmLimits()
    recorder?.follow()
    if !drainEnded, !(stdoutEOF && stderrEOF) {
      _ = clock.schedule(drainDeadline, queue) { [self] in
        endDrain()
        finishIfEnded()
      }
    }
    finishIfEnded()
  }

  /// 出力が閉じるのを待つ期限。経過時間の上限は、待つ時間にも効く。ただし、上限の直前に終わったリーダーの出力も汲み出せるように、
  /// 既定の猶予までは待つ。
  private var drainDeadline: TimerClock.Instant {
    let now = clock.now()
    let longest = now + spec.grace.drain
    guard let elapsedDeadline else { return longest }
    return min(longest, max(elapsedDeadline, now + Grace().drain))
  }

  /// リーダーが自分で終わった後、出力が閉じるのを待つのをやめる。
  private func endDrain() {
    guard !drainEnded else { return }
    drainEnded = true
    isOutputCutOff = !receiveRest()
  }

  /// リーダーが終わり、出力を待ち終えたら、残りを片付け、グループが空になったところで終える。
  private func finishIfEnded() {
    guard !finished, leaderExited, drainEnded || (stdoutEOF && stderrEOF) else { return }
    let isEmpty = LeftoverProcessGroup.members(of: pid).allSatisfy { $0 == pid }
    guard !isEmpty, !gaveUpGroup else { return finish() }
    endGroup()
    // グループが空になったことを知らせる仕組みは無いので、繰り返し調べる。
    queue.asyncAfter(deadline: .now() + Self.pollInterval) { [self] in finishIfEnded() }
  }

  private func finish() {
    // 残りが終わる直前に書いた出力は、読む番がまだ来ていないことがある。
    _ = receiveRest()
    finished = true
    recorder?.end()
    for source in sources where !source.isCancelled { source.cancel() }
    var status: Int32 = 0
    let reaped = waitpid(pid, &status, 0) == pid
    complete(stopReason ?? (reaped ? Ending(waitStatus: status) : .exited(-1)))
  }
}
