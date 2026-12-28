import Foundation
import OrbePaths
import OrbeTerminalWire

@MainActor
final class TerminalHostLink {
  enum ConnectFailure: Error {
    case notBundled
    case launchFailed(reason: String?)
    case notResponding
  }

  typealias Launch = @MainActor (_ arguments: [String]) async throws(ConnectFailure) -> pid_t

  private enum LaunchedHost {
    case launching
    case running(any DispatchSourceProcess)
    case failed(ConnectFailure)
  }

  private static let connectLimit = Duration.seconds(10)
  private static let retryInterval = Duration.milliseconds(10)
  private static let launchLimit = 3
  private static let stopLimit = Duration.seconds(7)

  var onLost: (() -> Void)?

  private let paths: TerminalHostPaths
  private let executable: URL?
  private let swapLimit: Duration
  private let launch: Launch
  private var connection: HostConnection?
  private var connecting: Task<Void, any Error>?
  private var launchedHost: LaunchedHost?

  init(
    _ paths: TerminalHostPaths, executable: URL? = nil, swapLimit: Duration = .seconds(60),
    launch: @escaping Launch
  ) {
    self.paths = paths
    self.executable = executable
    self.swapLimit = swapLimit
    self.launch = launch
  }

  convenience init(_ paths: TerminalHostPaths, resources: URL?) {
    let helpers = resources?.deletingLastPathComponent()
      .appendingPathComponent("Helpers", isDirectory: true)
    let executable = helpers?.appendingPathComponent(
      "OrbeTerminalHost.app/Contents/MacOS/orbe-terminal-host", isDirectory: false)
    self.init(paths, executable: executable) { arguments throws(ConnectFailure) in
      try await Self.runLauncher(in: helpers, arguments: arguments)
    }
  }

  func connect() async throws {
    guard connection == nil else { return }
    let connecting =
      connecting
      ?? Task {
        defer { self.connecting = nil }
        try await establish()
      }
    self.connecting = connecting
    try await connecting.value
  }

  func stopHost() async {
    connecting?.cancel()
    _ = await connecting?.result
    guard let connection = connection ?? HostConnection(to: paths.socket) else { return }
    self.connection = nil
    connection.send(.stopHost)
    let limit = Task {
      try await Task.sleep(for: Self.stopLimit, clock: .suspending)
      connection.killPeer()
    }
    await connection.waitUntilClosed()
    limit.cancel()
  }

  private func establish() async throws {
    let connection = try await reachHost()
    guard let executable, !isRunning(executable, on: connection) else { return adopt(connection) }
    let deadline = SuspendingClock.now + swapLimit
    connection.send(.swapHost(executable: executable.path))
    await connection.wait(for: \.hasSwapAnswer, until: deadline)
    try Task.checkCancellation()
    if !connection.isClosed { return adopt(connection) }
    guard SuspendingClock.now < deadline else { throw ConnectFailure.notResponding }
    adopt(try await reachHost())
  }

  private func isRunning(_ executable: URL, on connection: HostConnection) -> Bool {
    guard let running = connection.executable else { return false }
    return running == ExecutableIdentity.of(executable)
  }

  private func reachHost() async throws -> HostConnection {
    let deadline = SuspendingClock.now + Self.connectLimit
    var launches = 0
    if case .failed = launchedHost { launchedHost = nil }
    while true {
      if let connection = HostConnection(to: paths.socket) {
        await connection.wait(for: \.hasGreeted, until: deadline)
        if connection.hasGreeted, !connection.isClosed, !Task.isCancelled { return connection }
      }
      try Task.checkCancellation()
      guard SuspendingClock.now < deadline else { throw timeoutFailure }
      switch launchedHost {
      case nil:
        guard launches < Self.launchLimit else { throw ConnectFailure.launchFailed(reason: nil) }
        launches += 1
        launchHost()
      case .failed(let failure): throw failure
      case .launching, .running: break
      }
      try await Task.sleep(for: Self.retryInterval, clock: .suspending)
    }
  }

  private var timeoutFailure: ConnectFailure {
    if case .launching = launchedHost { .launchFailed(reason: nil) } else { .notResponding }
  }

  private func adopt(_ connection: HostConnection) {
    self.connection = connection
    connection.onClose = { [weak self, weak connection] in
      guard let self, self.connection === connection else { return }
      self.connection = nil
      onLost?()
    }
  }

  private func launchHost() {
    launchedHost = .launching
    Task {
      do throws(ConnectFailure) {
        watch(try await launch(paths.launchArguments))
      } catch {
        launchedHost = .failed(error)
      }
    }
  }

  private func watch(_ pid: pid_t) {
    guard pid > 0 else {
      launchedHost = nil
      return
    }
    let source = DispatchSource.makeProcessSource(
      identifier: pid, eventMask: .exit, queue: .main)
    source.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.launchedHost = nil }
    }
    launchedHost = .running(source)
    source.resume()
  }

  private static func runLauncher(
    in helpers: URL?, arguments: [String]
  ) async throws(ConnectFailure) -> pid_t {
    let app = helpers?.appendingPathComponent("OrbeTerminalHost.app", isDirectory: true)
    let launcher = helpers?.appendingPathComponent(
      "orbe-terminal-host-launcher", isDirectory: false)
    guard let app, let launcher,
      [app, launcher].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
    else { throw .notBundled }
    let process = Process()
    process.executableURL = launcher
    process.arguments = [app.path] + arguments
    let output = Pipe()
    process.standardOutput = output
    do {
      try await withCheckedThrowingContinuation { continuation in
        process.terminationHandler = { _ in continuation.resume() }
        do { try process.run() } catch { continuation.resume(throwing: error) }
      }
    } catch {
      throw .launchFailed(reason: error.localizedDescription)
    }
    let answer = String(
      bytes: output.fileHandleForReading.availableData, encoding: .utf8)?
      .trimmingCharacters(in: .newlines)
    guard process.terminationStatus == 0, let host = answer.flatMap(pid_t.init) else {
      throw .launchFailed(reason: answer)
    }
    return host
  }
}

@MainActor
private final class HostConnection {
  private(set) var hasGreeted = false
  private(set) var hasSwapAnswer = false
  private(set) var executable: String?
  private(set) var isClosed = false
  var onClose: (() -> Void)?

  private let descriptor: Int32
  private let connection: FramedConnection
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init?(to socket: String) {
    guard let descriptor = try? UnixSocket.connect(to: socket) else { return nil }
    self.descriptor = descriptor
    connection = FramedConnection(descriptor: descriptor, receiveQueue: .main, sendQueue: .main)
    connection.begin(
      onFrame: { [weak self] frame in MainActor.assumeIsolated { self?.receive(frame) } },
      onClose: { [weak self] in MainActor.assumeIsolated { self?.finish() } })
  }

  deinit {
    connection.close()
  }

  func send(_ message: ScreenMessage) {
    connection.send(message.frames)
  }

  func wait(
    for answer: KeyPath<HostConnection, Bool>, until deadline: SuspendingClock.Instant
  ) async {
    let limit = Task {
      try await Task.sleep(until: deadline, clock: .suspending)
      if !self[keyPath: answer] { connection.close() }
    }
    await withTaskCancellationHandler {
      while !self[keyPath: answer], !isClosed { await nextChange() }
    } onCancel: { [connection] in
      connection.close()
    }
    limit.cancel()
  }

  func waitUntilClosed() async {
    while !isClosed { await nextChange() }
  }

  func killPeer() {
    guard !isClosed, let process = UnixSocket.peerProcess(of: descriptor) else { return }
    kill(process, SIGKILL)
  }

  private func nextChange() async {
    await withCheckedContinuation { waiters.append($0) }
  }

  private func receive(_ frame: Frame) {
    switch HostMessage(frame) {
    case .hello(_, let executable):
      hasSwapAnswer = hasGreeted
      hasGreeted = true
      self.executable = executable
    case .swapRefused(let reason):
      hasSwapAnswer = true
      NSLog("%@", "[terminal] terminal host not swapped: \(reason)")
    default: return
    }
    notifyWaiters()
  }

  private func finish() {
    isClosed = true
    onClose?()
    notifyWaiters()
  }

  private func notifyWaiters() {
    let waiters = waiters
    self.waiters = []
    waiters.forEach { $0.resume() }
  }
}
