import Foundation

protocol ShellPATHProviding: AnyObject {
  func start()
  func value(wait: ShellPATH.Wait) -> String
}

extension ShellPATHProviding {
  func value() -> String {
    value(wait: .bounded)
  }
}

final class ShellPATH: ShellPATHProviding {
  nonisolated(unsafe) static var shared: any ShellPATHProviding = ShellPATH()

  nonisolated(unsafe) static var knownPathsOverride: [String]?

  static var knownPaths: [String] { knownPathsOverride ?? defaultKnownPaths }

  static let defaultKnownPaths = [
    "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
  ]

  static let probeTimeout: TimeInterval = 10

  private static let drainGrace: TimeInterval = 0.5

  static let syncWaitBudget: TimeInterval = 2

  enum Wait {
    case bounded
    case settled
  }

  private let probe: () -> String?
  private let clock: WaitClock
  private let stateFileURL: URL?
  private let condition = NSCondition()
  private var loginPATH: String?
  private var probing = false
  private var probeSettled = false
  private var diskChecked = false
  private var syncWaitRemaining = ShellPATH.syncWaitBudget

  init(
    probe: @escaping () -> String? = { ShellPATH.probeLoginShell() },
    clock: WaitClock = .wall
  ) {
    self.probe = probe
    self.clock = clock
    self.stateFileURL = AppStatePersistence.fileURL
  }

  func start() {
    condition.lock()
    let shouldRun = !probing && !probeSettled
    if shouldRun { probing = true }
    condition.unlock()
    guard shouldRun else { return }
    DispatchQueue.global(qos: .userInitiated).async { [self] in runProbe() }
  }

  func value(wait: Wait) -> String {
    start()
    return Self.compose(login: resolvedLogin(wait: wait))
  }

  private func resolvedLogin(wait: Wait) -> String? {
    condition.lock()
    defer { condition.unlock() }
    if let loginPATH { return loginPATH }
    if !diskChecked {
      diskChecked = true
      if AppStatePersistence.fileURL == stateFileURL,
        let cached = Self.sanitize(AppStatePersistence.load()?.cachedShellPath)
      {
        loginPATH = cached
        return cached
      }
    }
    guard probing else { return loginPATH }
    switch wait {
    case .bounded:
      let started = clock.now()
      let deadline = started + syncWaitRemaining
      while probing, clock.now() < deadline { clock.sleep(on: condition, until: deadline) }
      syncWaitRemaining = max(0, syncWaitRemaining - (clock.now() - started))
    case .settled:
      let deadline = clock.now() + Self.probeTimeout
      while probing, clock.now() < deadline { clock.sleep(on: condition, until: deadline) }
    }
    return loginPATH
  }

  private func runProbe() {
    let resolved = Self.sanitize(probe())
    condition.lock()
    probing = false
    probeSettled = true
    if let resolved { loginPATH = resolved }
    condition.broadcast()
    condition.unlock()
    guard let resolved else { return }
    let targetURL = stateFileURL
    DispatchQueue.main.async {
      guard AppStatePersistence.fileURL == targetURL else { return }
      guard AppStatePersistence.load()?.cachedShellPath != resolved else { return }
      AppStatePersistence.update { $0.cachedShellPath = resolved }
    }
  }

  static func sanitize(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard !trimmed.contains("\n"), !trimmed.contains("\r"), !trimmed.contains("\0") else {
      return nil
    }
    let dirs = trimmed.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    return dirs.isEmpty ? nil : dirs.joined(separator: ":")
  }

  static func compose(login: String?, known: [String] = knownPaths) -> String {
    let fromShell = login.map { $0.split(separator: ":").map(String.init) } ?? []
    var seen = Set<String>()
    var dirs: [String] = []
    for dir in fromShell + known {
      guard seen.insert(dir).inserted else { continue }
      dirs.append(dir)
    }
    return dirs.joined(separator: ":")
  }

  static func executable(named name: String, in path: String) -> String? {
    executable(named: name, inDirectories: path.split(separator: ":").map(String.init))
  }

  static func executable(named name: String, inDirectories directories: [String]) -> String? {
    for segment in directories where segment.hasPrefix("/") {
      let candidate = segment.hasSuffix("/") ? "\(segment)\(name)" : "\(segment)/\(name)"
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
        !isDirectory.boolValue, access(candidate, X_OK) == 0
      {
        return candidate
      }
    }
    return nil
  }

  static func probeLoginShell(
    shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
    clock: WaitClock = .wall
  ) -> String? {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: shell)
    proc.arguments = ["-l", "-i", "-c", "/usr/bin/env"]
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardInput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice

    let state = ProbeState(clock: clock)
    pipe.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
        state.noteEOF()
      } else {
        state.append(data)
      }
    }
    proc.terminationHandler = { _ in state.noteExit() }
    do { try proc.run() } catch {
      pipe.fileHandleForReading.readabilityHandler = nil
      return nil
    }
    defer { pipe.fileHandleForReading.readabilityHandler = nil }

    awaitProbe(proc, state: state, clock: clock)
    // swiftlint:disable:next optional_data_string_conversion
    let out = String(decoding: state.collected(), as: UTF8.self)
    let line = out.split(separator: "\n").last { $0.hasPrefix("PATH=") }
    return line.map { String($0.dropFirst("PATH=".count)) }
  }

  private static func awaitProbe(_ proc: Process, state: ProbeState, clock: WaitClock) {
    let deadline = clock.now() + probeTimeout
    while true {
      let progress = state.progress()
      if progress.finished { return }
      if let exitedAt = progress.exitedAt {
        let drain = min(exitedAt + drainGrace, deadline)
        guard clock.now() < drain else { return }
        state.wait(until: drain)
        continue
      }
      guard clock.now() < deadline else { break }
      state.wait(until: deadline)
    }
    proc.terminate()
  }

  private final class ProbeState: @unchecked Sendable {
    private let lock = NSLock()
    private let changed = DispatchSemaphore(value: 0)
    private let clock: WaitClock
    private var output = Data()
    private var eof = false
    private var exitedAt: WaitClock.Instant?

    init(clock: WaitClock) {
      self.clock = clock
    }

    func append(_ data: Data) { lock.withLock { output += data } }

    func noteEOF() {
      lock.withLock { eof = true }
      changed.signal()
    }

    func noteExit() {
      lock.withLock { if exitedAt == nil { exitedAt = clock.now() } }
      changed.signal()
    }

    func progress() -> (finished: Bool, exitedAt: WaitClock.Instant?) {
      lock.withLock { (eof && exitedAt != nil, exitedAt) }
    }

    func wait(until deadline: WaitClock.Instant) {
      clock.sleep(on: changed, until: deadline)
    }

    func collected() -> Data { lock.withLock { output } }
  }
}
