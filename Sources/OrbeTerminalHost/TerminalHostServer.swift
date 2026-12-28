import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

public final class TerminalHostServer: @unchecked Sendable {
  private let instance: HostInstance
  private let allowedUser: uid_t
  private let queue = DispatchQueue(label: "dev.orbe.terminal-host", qos: .userInitiated)
  private let openListener = DispatchGroup()
  private var acceptor: DispatchSourceRead?
  private var lifetime: HostLifetime?
  private let lock = NSLock()
  private var terminals: [TerminalID: HostedTerminal] = [:]

  public init(_ instance: HostInstance, allowedUser: uid_t = geteuid()) {
    self.instance = instance
    self.allowedUser = allowedUser
  }

  var executable: String? { instance.executable }

  public func start(_ lifetime: HostLifetime, resuming handover: Handover? = nil) {
    self.lifetime = lifetime
    if let handover { resume(handover, lifetime) }
    let acceptor = DispatchSource.makeReadSource(fileDescriptor: instance.listener, queue: queue)
    self.acceptor = acceptor
    openListener.enter()
    acceptor.setEventHandler { [self] in accept() }
    acceptor.setCancelHandler { [self] in
      instance.close()
      openListener.leave()
    }
    acceptor.resume()
  }

  public func stop() {
    acceptor?.cancel()
    // 戻った直後にプロセスが終わることがあるので、ソケットを消し終えるまで待つ。
    openListener.wait()
    lock.withLock { terminals }.values.forEach { $0.stop() }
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

  private func resume(_ handover: Handover, _ lifetime: HostLifetime) {
    handover.closeOnExec()
    if let limit = handover.openFileLimit { OpenFileLimit.original = limit }
    let connection = handover.connection.flatMap { descriptor in
      lifetime.admitConnection()
        ? TerminalConnection(descriptor: descriptor, server: self, lifetime: lifetime) : nil
    }
    lock.withLock {
      let resumed = handover.terminals.concurrentMap { ($0.id, resume($0, lifetime)) }
      for (id, terminal) in resumed { terminals[id] = terminal }
    }
    connection?.begin()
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

  private func accept() {
    guard let descriptor = try? UnixSocket.accept(from: instance.listener) else { return }
    guard UnixSocket.peerUser(of: descriptor) == allowedUser,
      let lifetime, lifetime.admitConnection()
    else {
      close(descriptor)
      return
    }
    TerminalConnection(descriptor: descriptor, server: self, lifetime: lifetime).begin()
  }
}
