import AppKit
import OrbePaths
import OrbeTerminalWire

@MainActor
final class TerminalHostLink {
  enum ConnectFailure: Error {
    case notBundled
    case launchFailed((any Error)?)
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
  private let launch: Launch
  private var connection: HostConnection?
  private var connecting: Task<Void, any Error>?
  private var launchedHost: LaunchedHost?

  init(_ paths: TerminalHostPaths, launch: @escaping Launch) {
    self.paths = paths
    self.launch = launch
  }

  convenience init(_ paths: TerminalHostPaths, resources: URL?) {
    let app = resources?.deletingLastPathComponent()
      .appendingPathComponent("Helpers/OrbeTerminalHost.app", isDirectory: true)
    self.init(paths) { arguments throws(ConnectFailure) in
      try await Self.open(app, arguments: arguments)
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
    let deadline = SuspendingClock.now + Self.connectLimit
    var launches = 0
    if case .failed = launchedHost { launchedHost = nil }
    while true {
      if let connection = HostConnection(to: paths.socket) {
        await connection.waitForGreeting(until: deadline)
        if connection.hasGreeted, !connection.isClosed, !Task.isCancelled {
          return adopt(connection)
        }
      }
      try Task.checkCancellation()
      guard SuspendingClock.now < deadline else { throw timeoutFailure }
      switch launchedHost {
      case nil:
        guard launches < Self.launchLimit else { throw ConnectFailure.launchFailed(nil) }
        launches += 1
        launchHost()
      case .failed(let failure): throw failure
      case .launching, .running: break
      }
      try await Task.sleep(for: Self.retryInterval, clock: .suspending)
    }
  }

  private var timeoutFailure: ConnectFailure {
    if case .launching = launchedHost { .launchFailed(nil) } else { .notResponding }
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

  private static func open(
    _ app: URL?, arguments: [String]
  ) async throws(ConnectFailure) -> pid_t {
    guard let app, FileManager.default.fileExists(atPath: app.path) else {
      throw .notBundled
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = arguments
    configuration.createsNewApplicationInstance = true
    configuration.activates = false
    configuration.addsToRecentItems = false
    configuration.promptsUserIfNeeded = false
    do {
      return try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        .processIdentifier
    } catch {
      throw .launchFailed(error)
    }
  }
}

@MainActor
private final class HostConnection {
  private(set) var hasGreeted = false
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

  func waitForGreeting(until deadline: SuspendingClock.Instant) async {
    let limit = Task {
      try await Task.sleep(until: deadline, clock: .suspending)
      if !hasGreeted { connection.close() }
    }
    await withTaskCancellationHandler {
      while !hasGreeted, !isClosed { await nextChange() }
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
    guard case .hello = HostMessage(frame) else { return }
    hasGreeted = true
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
