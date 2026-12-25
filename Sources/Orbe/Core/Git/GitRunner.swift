import Foundation

final class GitRunner {
  static let shared = GitRunner()

  private let queue = DispatchQueue(
    label: "dev.orbe.git", qos: .userInitiated, attributes: .concurrent)
  private static let idleTimeout: TimeInterval = 120

  private let clock: WaitClock

  private static let terminationGrace: TimeInterval = 2

  init(clock: WaitClock = .wall) {
    self.clock = clock
  }

  func run(
    _ args: [String], cwd: String, stdin: Data? = nil, environment: [String: String] = [:],
    onProgress: ((String) -> Void)? = nil, handle: Handle = Handle(),
    completion: @escaping (Output) -> Void
  ) {
    run(
      args, cwd: cwd, stdin: stdin, environment: environment, onProgress: onProgress,
      handle: handle, transform: { $0 }, completion: completion)
  }

  func run<Value>(
    _ args: [String], cwd: String, stdin: Data? = nil, environment: [String: String] = [:],
    onProgress: ((String) -> Void)? = nil, handle: Handle = Handle(),
    transform: @escaping (Output) -> Value, completion: @escaping (Value) -> Void
  ) {
    let state = RunState(
      clock: clock, idleTimeout: handle.isAttended ? nil : Self.idleTimeout,
      onStderrLine: onProgress.map { deliver in
        { line in DispatchQueue.main.async { deliver(line) } }
      })
    queue.async {
      let result = transform(
        self.execute(
          args, cwd: cwd, launch: Launch(stdin: stdin, environment: environment), state: state,
          handle: handle))
      DispatchQueue.main.async { completion(result) }
    }
  }

  func runSync(_ args: [String], cwd: String, stdin: Data? = nil) -> Output {
    execute(
      args, cwd: cwd, launch: Launch(stdin: stdin),
      state: RunState(clock: clock, idleTimeout: Self.idleTimeout),
      handle: Handle())
  }

  func stream(
    _ args: [String], cwd: String, environment: [String: String] = [:],
    qualityOfService: QualityOfService = .default,
    onOutput: @escaping (Data) -> Void, completion: @escaping (Output) -> Void
  ) -> Handle {
    let state = RunState(clock: clock, idleTimeout: nil, onStdout: onOutput)
    let handle = Handle(attended: true)
    queue.async {
      completion(
        self.execute(
          args, cwd: cwd,
          launch: Launch(environment: environment, qualityOfService: qualityOfService),
          state: state, handle: handle))
    }
    return handle
  }

  final class Handle: @unchecked Sendable {
    let isAttended: Bool
    private let lock = NSLock()
    private var cancelled = false
    private var attached: [ObjectIdentifier: any GitCancellable] = [:]

    init(attended: Bool = false) {
      isAttended = attended
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
      let targets = lock.withLock {
        cancelled = true
        return Array(attached.values)
      }
      for target in targets { target.cancel() }
    }

    func attach(_ target: any GitCancellable) -> Bool {
      lock.withLock {
        guard !cancelled else { return false }
        attached[ObjectIdentifier(target)] = target
        return true
      }
    }

    func detach(_ target: any GitCancellable) {
      _ = lock.withLock { attached.removeValue(forKey: ObjectIdentifier(target)) }
    }
  }

  private struct Launch {
    var stdin: Data?
    var environment: [String: String] = [:]
    var qualityOfService: QualityOfService = .default
  }

  private func execute(
    _ args: [String], cwd: String, launch: Launch, state: RunState, handle: Handle
  ) -> Output {
    defer { state.releaseOutput() }
    let notStarted = Output(
      status: -1, stdout: Data(), stderr: Data(), ending: .cancelled, exited: false)
    guard handle.attach(state) else { return notStarted }
    defer { handle.detach(state) }
    let process = Process()
    process.qualityOfService = launch.qualityOfService
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = args
    process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
    process.environment = Self.environment().merging(launch.environment) { _, added in added }

    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    let input: Pipe? = launch.stdin != nil ? Pipe() : nil
    if let input { process.standardInput = input }

    collect(out, into: state, isStdout: true)
    collect(err, into: state, isStdout: false)
    process.terminationHandler = { _ in state.noteExit() }

    guard !state.progress().cancelled else {
      detach(out, err)
      return notStarted
    }
    do {
      try process.run()
    } catch {
      detach(out, err)
      return Output(
        status: -1, stdout: Data(), stderr: Data("\(error.localizedDescription)\n".utf8),
        ending: .launchFailed, exited: false)
    }
    if let input, let stdin = launch.stdin {
      DispatchQueue.global(qos: .userInitiated).async {
        try? input.fileHandleForWriting.write(contentsOf: stdin)
        try? input.fileHandleForWriting.close()
      }
    }

    let ending = awaitCompletion(of: process, state: state)
    detach(out, err)
    let collected = state.collected()
    let exited = state.hasExited
    return Output(
      status: exited ? process.terminationStatus : -1,
      stdout: collected.stdout, stderr: collected.stderr, ending: ending, exited: exited)
  }

  private func awaitCompletion(of process: Process, state: RunState) -> Ending {
    while true {
      let progress = state.progress()
      if progress.finished { return .completed }
      if progress.cancelled, progress.exitedAt == nil { break }
      if let exitedAt = progress.exitedAt {
        let drain = exitedAt + Self.terminationGrace
        guard clock.now() < drain else { return .completed }
        state.wait(until: drain)
        continue
      }
      guard let idleTimeout = state.idleTimeout else {
        state.wait(until: nil)
        continue
      }
      let deadline = progress.lastActivity + idleTimeout
      guard clock.now() < deadline else { break }
      state.wait(until: deadline)
    }
    let cancelled = state.progress().cancelled
    process.terminate()
    let grace = clock.now() + Self.terminationGrace
    while !state.progress().finished, clock.now() < grace { state.wait(until: grace) }
    return cancelled ? .cancelled : .timedOut
  }

  private func collect(_ pipe: Pipe, into state: RunState, isStdout: Bool) {
    pipe.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
        state.noteEOF()
      } else {
        state.append(data, isStdout: isStdout)
      }
    }
  }

  private func detach(_ pipes: Pipe...) {
    for pipe in pipes { pipe.fileHandleForReading.readabilityHandler = nil }
  }

  fileprivate struct RunProgress {
    let finished: Bool
    let lastActivity: WaitClock.Instant
    let exitedAt: WaitClock.Instant?
    let cancelled: Bool
  }

  fileprivate final class RunState: GitCancellable {
    private let lock = NSLock()
    private let changed = DispatchSemaphore(value: 0)
    private let clock: WaitClock
    private var stdout = Data()
    private var stderr = Data()
    private var openPipes = 2
    private var exitedAt: WaitClock.Instant?
    private var lastActivity: WaitClock.Instant
    private var cancelled = false
    let idleTimeout: TimeInterval?
    private let streams: Bool
    private var onStdout: ((Data) -> Void)?

    private var onStderrLine: ((String) -> Void)?
    private var stderrRest = Data()

    init(
      clock: WaitClock, idleTimeout: TimeInterval?, onStdout: ((Data) -> Void)? = nil,
      onStderrLine: ((String) -> Void)? = nil
    ) {
      self.clock = clock
      lastActivity = clock.now()
      self.idleTimeout = idleTimeout
      streams = onStdout != nil
      self.onStdout = onStdout
      self.onStderrLine = onStderrLine
    }

    var hasExited: Bool { lock.withLock { exitedAt != nil } }

    func append(_ data: Data, isStdout: Bool) {
      let forward = lock.withLock { () -> (() -> Void)? in
        lastActivity = clock.now()
        guard isStdout else {
          stderr += data
          guard let onStderrLine else { return nil }
          stderrRest += data
          let lines = takeStderrLines()
          return { lines.forEach(onStderrLine) }
        }
        guard streams else {
          stdout += data
          return nil
        }
        return onStdout.map { deliver in { deliver(data) } }
      }
      forward?()
    }

    func releaseOutput() {
      let rest = lock.withLock { () -> (String, (String) -> Void)? in
        onStdout = nil
        defer {
          onStderrLine = nil
          stderrRest = Data()
        }
        let text = GitRunner.lossyUTF8(stderrRest)
        guard let onStderrLine, !text.isEmpty else { return nil }
        return (text, onStderrLine)
      }
      if let (line, deliver) = rest { deliver(line) }
    }

    private func takeStderrLines() -> [String] {
      guard let last = stderrRest.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) else { return [] }
      let complete = stderrRest[..<last]
      stderrRest = Data(stderrRest[stderrRest.index(after: last)...])
      return complete.split(whereSeparator: { $0 == 0x0A || $0 == 0x0D })
        .map(GitRunner.lossyUTF8)
    }

    func cancel() {
      lock.withLock { cancelled = true }
      changed.signal()
    }

    func noteEOF() {
      lock.withLock { openPipes -= 1 }
      changed.signal()
    }

    func noteExit() {
      lock.withLock { if exitedAt == nil { exitedAt = clock.now() } }
      changed.signal()
    }

    func progress() -> RunProgress {
      lock.withLock {
        RunProgress(
          finished: exitedAt != nil && openPipes == 0, lastActivity: lastActivity,
          exitedAt: exitedAt, cancelled: cancelled)
      }
    }

    func wait(until deadline: WaitClock.Instant?) {
      clock.sleep(on: changed, until: deadline)
    }

    func collected() -> (stdout: Data, stderr: Data) { lock.withLock { (stdout, stderr) } }
  }
}

protocol GitCancellable: AnyObject {
  func cancel()
}
