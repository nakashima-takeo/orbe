import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

public final class TerminalHostServer: @unchecked Sendable {
  private static let connectionCheckInterval: useconds_t = 10_000

  let instance: HostInstance
  private let allowedUser: uid_t
  private let now: @Sendable () -> FrameQueue.Instant
  private let queue = DispatchQueue(label: "dev.orbe.terminal-host", qos: .userInitiated)
  // 報告を送る途中で止まった相手を待つ間も、画面側の接続を受け付ける。
  private let reportQueue = DispatchQueue(
    label: "dev.orbe.terminal-host.reports", qos: .userInitiated)
  private let openListeners = DispatchGroup()
  private var acceptor: (any DispatchSourceRead)?
  private var reportAcceptor: (any DispatchSourceRead)?
  private var lifetime: HostLifetime?
  private let lock = NSLock()
  private var terminals: [TerminalID: HostedTerminal] = [:]
  private var connections: [ObjectIdentifier: TerminalConnection] = [:]
  private var isSwapping = false

  public convenience init(_ instance: HostInstance) { self.init(instance, allowedUser: geteuid()) }

  init(
    _ instance: HostInstance, allowedUser: uid_t,
    now: @escaping @Sendable () -> FrameQueue.Instant = { .now }
  ) {
    self.instance = instance
    self.allowedUser = allowedUser
    self.now = now
  }

  var executable: String? { instance.executable }

  public func start(_ lifetime: HostLifetime, resuming handover: Handover? = nil) {
    self.lifetime = lifetime
    let connection = handover.flatMap { resume($0, lifetime) }
    acceptor = makeAcceptor(
      on: instance.listener, queue: queue, onConnection: { [self] in accept() },
      onCancel: { [self] in instance.close() })
    reportAcceptor = instance.reportListener.map { listener in
      makeAcceptor(
        on: listener, queue: reportQueue, onConnection: { [self] in receiveReport(from: listener) },
        onCancel: { [self] in instance.closeReportListener() })
    }
    acceptor?.resume()
    reportAcceptor?.resume()
    // 引き継いだ接続からは、すぐに停止が届くことがある。受け付けを始める前に届くと、ソケットを消さずに終わる。
    connection?.begin()
  }

  public func stop() {
    acceptor?.cancel()
    reportAcceptor?.cancel()
    // 戻った直後にプロセスが終わることがあるので、ソケットを消し終えるまで待つ。
    openListeners.wait()
    lock.withLock { terminals }.values.forEach { $0.stop() }
    lock.withLock { connections }.values.forEach { $0.announceEnding() }
  }

  func connectionClosed(_ connection: TerminalConnection) {
    lock.withLock { connections[ObjectIdentifier(connection)] = nil }
    lifetime?.connectionClosed()
  }

  func launch(_ request: LaunchRequest, input: [UInt8]) throws(Refusal) -> HostedTerminal {
    lock.lock()
    defer { lock.unlock() }
    guard terminals[request.id] == nil else { throw .idInUse }
    guard let lifetime, lifetime.admitTerminal() else {
      throw .launchFailed(errno: ECANCELED)
    }
    let launch = ShellLaunch(
      arguments: request.arguments, environment: request.environment,
      workingDirectory: request.workingDirectory, input: input)
    do {
      let terminal = try HostedTerminal.start(
        launch, size: request.size, launchSettings: request.launchSettings,
        settings: request.settings
      ) { [weak self] in self?.removeIfExited(request.id, $0) }
      terminals[request.id] = terminal
      return terminal
    } catch {
      lifetime.terminalEnded()
      throw .launchFailed(errno: (error as? POSIXError)?.code.rawValue ?? ENOMEM)
    }
  }

  func terminal(_ id: TerminalID) throws(Refusal) -> HostedTerminal {
    guard let terminal = lock.withLock({ terminals[id] }) else { throw .terminalNotFound }
    return terminal
  }

  func discardInput(
    of owner: String, notifying queue: DispatchQueue, completion: @escaping @Sendable () -> Void
  ) {
    let group = DispatchGroup()
    lock.withLock { terminals }.values.forEach { $0.discardInput(of: owner, in: group) }
    group.notify(queue: queue, execute: completion)
  }

  func runningTerminals() -> [RunningTerminal] {
    lock.withLock { terminals }.sorted { $0.key.rawValue < $1.key.rawValue }
      .compactMap { id, terminal in terminal.running(as: id) }
  }

  func swap(to executable: HostExecutable, requestedBy connection: TerminalConnection) {
    let isFirst = lock.withLock {
      defer { isSwapping = true }
      return !isSwapping
    }
    guard isFirst else { return connection.refuseSwap(.alreadySwapping) }
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      let failure = HostSwap(executable: executable, server: self, connection: connection).run()
      lock.withLock { isSwapping = false }
      connection.refuseSwap(failure)
    }
  }

  func isSwapRequested(by connection: TerminalConnection) -> Bool {
    lock.withLock { connections[ObjectIdentifier(connection)] != nil }
      && lifetime?.isEnding == false
  }

  // body の間、残る接続は、読み取りを止めた connection だけになる。新しい接続も報告も終了の指示も届かず、接続が残っているので終了の要求にも従わない。
  func withOnlyConnection(
    _ connection: TerminalConnection, until deadline: DispatchTime,
    _ body: ([TerminalID: HostedTerminal]) throws -> Never
  ) throws -> Never {
    try queue.sync {
      guard let lifetime, connection.suspend() else {
        throw HostSwap.Failure.connectionClosed
      }
      defer { connection.resume() }
      try waitUntilReady(lifetime, until: deadline)
      reportQueue.sync { reportAcceptor?.suspend() }
      defer { reportAcceptor?.resume() }
      try body(lock.withLock { terminals })
    }
  }

  private func waitUntilReady(
    _ lifetime: HostLifetime, until deadline: DispatchTime
  ) throws(HostSwap.Failure) {
    while true {
      switch lifetime.swapReadiness {
      case .ready: return
      case .ending: throw .hostEnding
      case .otherConnections:
        guard .now() < deadline else { throw .otherConnections }
        // つながったままの追加の画面があると、入れ替えを断り続ける。
        lock.withLock { connections }.values.forEach { $0.closeIfAdditional() }
        usleep(Self.connectionCheckInterval)
      }
    }
  }

  private func resume(_ handover: Handover, _ lifetime: HostLifetime) -> TerminalConnection? {
    handover.takeDescriptors()
    if let limit = handover.openFileLimit { OpenFileLimit.original = limit }
    let connection = handover.connection.flatMap { descriptor in
      lifetime.admitConnection() ? makeConnection(on: descriptor, lifetime) : nil
    }
    lock.withLock {
      let resumed = handover.terminals.concurrentMap { ($0.id, resume($0, lifetime)) }
      for (id, terminal) in resumed { terminals[id] = terminal }
    }
    return connection
  }

  private func resume(_ handover: TerminalHandover, _ lifetime: HostLifetime) -> HostedTerminal? {
    guard lifetime.admitTerminal() else { return nil }
    let id = handover.id
    if let terminal = try? HostedTerminal.resume(
      handover, onEvent: { [weak self] in self?.removeIfExited(id, $0) })
    {
      return terminal
    }
    close(handover.shell.pty)
    lifetime.terminalEnded()
    return nil
  }

  private func removeIfExited(_ id: TerminalID, _ event: HostedTerminal.Event) {
    guard case .exited = event else { return }
    lock.withLock { terminals[id] = nil }
    lifetime?.terminalEnded()
  }

  private func makeAcceptor(
    on listener: Int32, queue: DispatchQueue, onConnection: @escaping @Sendable () -> Void,
    onCancel: @escaping @Sendable () -> Void
  ) -> any DispatchSourceRead {
    let acceptor = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
    openListeners.enter()
    acceptor.setEventHandler(handler: onConnection)
    acceptor.setCancelHandler { [openListeners] in
      onCancel()
      openListeners.leave()
    }
    return acceptor
  }

  // 1 件を読み切るまで次を受け付けない。並行して読むと、後の報告が先に端末へ渡ることがある。
  private func receiveReport(from listener: Int32) {
    guard let descriptor = try? UnixSocket.accept(from: listener) else { return }
    guard UnixSocket.peerUser(of: descriptor) == allowedUser,
      let report = ReportReader.read(from: descriptor),
      let header = AgentHookReport.header(in: report),
      let terminal = lock.withLock({ terminals[header.terminal] })
    else {
      close(descriptor)
      return
    }
    // 閉じると hook が終わり、CLI が次の通知を端末に書く。並べ終える前に閉じると、その通知が報告より先に並ぶ。
    terminal.addReport(report, header) { close(descriptor) }
  }

  private func accept() {
    guard let descriptor = try? UnixSocket.accept(from: instance.listener) else { return }
    guard UnixSocket.peerUser(of: descriptor) == allowedUser,
      let lifetime, lifetime.admitConnection()
    else {
      close(descriptor)
      return
    }
    makeConnection(on: descriptor, lifetime).begin()
  }

  private func makeConnection(
    on descriptor: Int32, _ lifetime: HostLifetime
  ) -> TerminalConnection {
    let connection = TerminalConnection(
      descriptor: descriptor, server: self, lifetime: lifetime, now: now)
    lock.withLock { connections[ObjectIdentifier(connection)] = connection }
    return connection
  }
}
