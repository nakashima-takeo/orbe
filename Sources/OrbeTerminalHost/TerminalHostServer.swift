import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

public final class TerminalHostServer: @unchecked Sendable {
  private let listener: Int32
  private let allowedUser: uid_t
  private let queue = DispatchQueue(label: "dev.orbe.terminal-host", qos: .userInitiated)
  private var acceptor: DispatchSourceRead?
  private let lock = NSLock()
  private var terminals: [TerminalID: HostedTerminal] = [:]

  public init(listener: Int32, allowedUser: uid_t = geteuid()) {
    self.listener = listener
    self.allowedUser = allowedUser
  }

  public func start() {
    let acceptor = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
    self.acceptor = acceptor
    acceptor.setEventHandler { [self] in accept() }
    acceptor.resume()
  }

  func launch(_ request: LaunchRequest, input: [UInt8]) throws(Refusal) -> HostedTerminal {
    lock.lock()
    defer { lock.unlock() }
    guard terminals[request.id] == nil else { throw .idInUse }
    let launch = ShellLaunch(
      arguments: request.arguments, environment: request.environment,
      workingDirectory: request.workingDirectory, input: input)
    do {
      let terminal = try HostedTerminal.start(
        launch, size: request.size, launchSettings: request.launchSettings,
        settings: request.settings
      ) { [weak self] event in
        if case .exited = event { self?.remove(request.id) }
      }
      terminals[request.id] = terminal
      return terminal
    } catch {
      throw .launchFailed(errno: (error as? POSIXError)?.code.rawValue ?? ENOMEM)
    }
  }

  func terminal(_ id: TerminalID) throws(Refusal) -> HostedTerminal {
    guard let terminal = lock.withLock({ terminals[id] }) else { throw .terminalNotFound }
    return terminal
  }

  private func remove(_ id: TerminalID) {
    lock.withLock { terminals[id] = nil }
  }

  private func accept() {
    guard let descriptor = try? UnixSocket.accept(from: listener) else { return }
    guard UnixSocket.peerUser(of: descriptor) == allowedUser else {
      close(descriptor)
      return
    }
    TerminalConnection(descriptor: descriptor, server: self).begin()
  }
}
