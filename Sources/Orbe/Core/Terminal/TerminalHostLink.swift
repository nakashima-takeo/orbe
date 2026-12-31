import Foundation
import OrbePaths
import OrbeTerminalWire
import os

@MainActor
final class TerminalHostLink {
  enum ConnectFailure: Error {
    case notBundled
    case launchRejected(reason: String)
    case exitedAtLaunch
  }

  enum HostEnd {
    case quit
    case crashed
  }

  typealias Launch = @MainActor (_ arguments: [String]) async throws(ConnectFailure) -> pid_t

  private enum LaunchedHost {
    case launching(id: Int, Task<Void, Never>)
    case running(any DispatchSourceProcess)
    case failed(ConnectFailure)
  }

  private static let retryInterval = Duration.milliseconds(10)
  private static let launchLimit = 3
  private static let stopLimit = Duration.seconds(7)

  var onUnresponsiveChange: ((_ isUnresponsive: Bool) -> Void)?
  var onLost: ((HostEnd) -> Void)?

  private let paths: TerminalHostPaths
  private let executable: URL?
  private let answerLimit: Duration
  private let swapLimit: Duration
  private let launch: Launch
  private var connection: HostConnection?
  private var awaitedConnection: HostConnection?
  private var connecting: Task<[RunningTerminal], any Error>?
  private var stopping: Task<Void, Never>?
  private var launchedHost: LaunchedHost?
  private var latestLaunch = 0
  private var responseLimit: Task<Void, any Error>?
  private var isUnresponsive = false {
    didSet { if isUnresponsive != oldValue { onUnresponsiveChange?(isUnresponsive) } }
  }

  init(
    _ paths: TerminalHostPaths, executable: URL? = nil, answerLimit: Duration = .seconds(10),
    swapLimit: Duration = .seconds(60), launch: @escaping Launch
  ) {
    self.paths = paths
    self.executable = executable
    self.answerLimit = answerLimit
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

  var mayReachRemainingHost: Bool { stopping == nil && launchedHost == nil }

  @discardableResult
  func connect() async throws -> [RunningTerminal] {
    while let stopping { await stopping.value }
    let connecting =
      connecting
      ?? Task {
        defer { self.connecting = nil }
        return try await establish()
      }
    self.connecting = connecting
    return try await connecting.value
  }

  func stopHost() async {
    if stopping == nil {
      // つなぐ処理をやめると、応答を待っている接続は閉じる。ソケットのファイルが消えていると、もうつなげない。
      let current = connection ?? awaitedConnection
      connecting?.cancel()
      connection = nil
      stopping = Task {
        defer { stopping = nil }
        _ = await connecting?.result
        let isOpen = current?.isClosed == false
        if let connection = isOpen ? current : HostConnection(to: paths.socket) {
          await stopHost(on: connection)
        } else {
          await killLaunchedHost()
        }
      }
    }
    await stopping?.value
  }

  func leave() {
    connecting?.cancel()
    if case .launching(_, let launching) = launchedHost { launching.cancel() }
    endResponseLimit()
    connection = nil
  }

  private func stopHost(on connection: HostConnection) async {
    connection.send(.stopHost)
    let limit = Task {
      try await Task.sleep(for: Self.stopLimit, clock: .suspending)
      connection.killPeer()
    }
    await connection.waitUntilClosed()
    limit.cancel()
  }

  private func killLaunchedHost() async {
    let limit = SuspendingClock.now + Self.stopLimit
    while case .launching = launchedHost, SuspendingClock.now < limit {
      try? await Task.sleep(for: Self.retryInterval, clock: .suspending)
    }
    if case .launching(_, let launching) = launchedHost {
      // 続けると、次に起動した端末ホストを、この起動のものと取り違えて強制終了する。
      launching.cancel()
      launchedHost = nil
    }
    guard case .running(let host) = launchedHost else { return }
    kill(host.handle, SIGKILL)
    while case .running = launchedHost {
      try? await Task.sleep(for: Self.retryInterval, clock: .suspending)
    }
  }

  private func establish() async throws -> [RunningTerminal] {
    defer {
      endResponseLimit()
      awaitedConnection = nil
    }
    if let connection, let terminals = try await runningTerminals(on: connection) {
      return terminals
    }
    if case .failed = launchedHost { launchedHost = nil }
    var launches = 0
    var connection = try await reachCurrentHost(launches: &launches)
    while true {
      if let terminals = try await runningTerminals(on: connection) {
        adopt(connection)
        return terminals
      }
      try await Task.sleep(for: Self.retryInterval, clock: .suspending)
      connection = try await reachHost(launches: &launches)
    }
  }

  private func runningTerminals(
    on connection: HostConnection
  ) async throws -> [RunningTerminal]? {
    connection.requestTerminals()
    startResponseLimit(answerLimit)
    await connection.wait(for: \.hasTerminalList)
    endResponseLimit()
    try Task.checkCancellation()
    return connection.isClosed ? nil : connection.terminals
  }

  private func reachCurrentHost(launches: inout Int) async throws -> HostConnection {
    let connection = try await reachHost(launches: &launches)
    guard let executable, !isRunning(executable, on: connection) else { return connection }
    connection.send(.swapHost(executable: executable.path))
    startResponseLimit(swapLimit)
    await connection.wait(for: \.hasSwapAnswer)
    endResponseLimit()
    try Task.checkCancellation()
    return connection.isClosed ? try await reachHost(launches: &launches) : connection
  }

  private func isRunning(_ executable: URL, on connection: HostConnection) -> Bool {
    guard let running = connection.executable else { return false }
    return running == ExecutableIdentity.of(executable)
  }

  private func reachHost(launches: inout Int) async throws -> HostConnection {
    while true {
      if let connection = HostConnection(to: paths.socket) {
        awaitedConnection = connection
        startResponseLimit(answerLimit)
        await connection.wait(for: \.hasGreeted)
        if connection.hasGreeted, !connection.isClosed, !Task.isCancelled {
          endResponseLimit()
          return connection
        }
      }
      try Task.checkCancellation()
      switch launchedHost {
      case nil:
        endResponseLimit()
        guard launches < Self.launchLimit else { throw ConnectFailure.exitedAtLaunch }
        launches += 1
        launchHost()
      case .failed(let failure): throw failure
      case .launching: endResponseLimit()
      case .running: startResponseLimit(answerLimit)
      }
      try await Task.sleep(for: Self.retryInterval, clock: .suspending)
    }
  }

  private func startResponseLimit(_ limit: Duration) {
    guard responseLimit == nil else { return }
    responseLimit = Task {
      try await Task.sleep(for: limit, clock: .suspending)
      try Task.checkCancellation()
      isUnresponsive = true
    }
  }

  private func endResponseLimit() {
    responseLimit?.cancel()
    responseLimit = nil
    isUnresponsive = false
  }

  private func adopt(_ connection: HostConnection) {
    self.connection = connection
    connection.onClose = { [weak self, weak connection] in
      guard let self, let connection, self.connection === connection else { return }
      self.connection = nil
      onLost?(connection.isHostEnding ? .quit : .crashed)
    }
  }

  private func launchHost() {
    latestLaunch += 1
    let id = latestLaunch
    let launching = Task {
      do throws(ConnectFailure) {
        let host = try await launch(paths.launchArguments)
        if isLaunching(id) { watch(host) } else if host > 0 { kill(host, SIGKILL) }
      } catch {
        if isLaunching(id) { launchedHost = .failed(error) }
      }
    }
    launchedHost = .launching(id: id, launching)
  }

  private func isLaunching(_ id: Int) -> Bool {
    if case .launching(id, _) = launchedHost { true } else { false }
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
}

@MainActor
private final class HostConnection {
  private static let swapKind = ScreenMessage.swapHost(executable: "").frames[0].kind

  private(set) var hasGreeted = false
  private(set) var hasSwapAnswer = false
  private(set) var hasTerminalList = false
  private(set) var terminals: [RunningTerminal] = []
  private(set) var executable: String?
  private(set) var isHostEnding = false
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

  func requestTerminals() {
    hasTerminalList = false
    terminals = []
    send(.listTerminals)
  }

  func wait(for answer: KeyPath<HostConnection, Bool>) async {
    await withTaskCancellationHandler {
      while !self[keyPath: answer], !isClosed, !Task.isCancelled { await nextChange() }
    } onCancel: {
      Task { @MainActor [weak self] in self?.notifyWaiters() }
    }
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
      Log.terminal.warning("terminal host not swapped: \(reason, privacy: .private)")
    case .unsupported(Self.swapKind): hasSwapAnswer = true
    case .listedTerminal(let terminal): terminals.append(terminal)
    case .terminalListEnd: hasTerminalList = true
    case .ending: isHostEnding = true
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
