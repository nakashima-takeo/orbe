import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

final class HostTerminalConnection: @unchecked Sendable {
  enum Event: Equatable {
    case refused(Refusal)
    case title(String)
    case workingDirectory(String)
    case exited(ShellExit)
    case disconnected

    fileprivate var isLast: Bool {
      switch self {
      case .refused, .exited, .disconnected: true
      case .title, .workingDirectory: false
      }
    }
  }

  private typealias Request = (ScreenEncoding) -> ScreenMessage

  private let receiveQueue = DispatchQueue(
    label: "dev.orbe.host-terminal.receive", qos: .userInitiated)
  private let connection: FramedConnection
  private let onEvent: (Event) -> Void
  private var hasEnded = false
  private var isAttached = false
  private var onScreenMessage: ((HostMessage) -> Void)?
  private var awaitsScreen = false
  private var unshownExit: ShellExit?
  private let lock = NSLock()
  private var readableEncoding = ScreenEncoding.vt
  private var requestsBeforeAttach: [Request]? = []

  init(descriptor: Int32, onEvent: @escaping (Event) -> Void) {
    self.onEvent = onEvent
    connection = FramedConnection(
      descriptor: descriptor, receiveQueue: receiveQueue,
      sendQueue: DispatchQueue(label: "dev.orbe.host-terminal.send", qos: .userInitiated))
    connection.begin(
      onFrame: { [weak self] in self?.receive($0) },
      onClose: { [weak self] in self?.receiveEnd() })
  }

  deinit {
    sendRequestsBeforeAttach()
    connection.close()
  }

  func launch(
    _ launch: ShellLaunch, as id: TerminalID, size: TerminalSize,
    launchSettings: TerminalLaunchSettings, settings: TerminalSettings
  ) throws {
    let request = LaunchRequest(
      id: id, arguments: launch.arguments, environment: launch.environment,
      workingDirectory: launch.workingDirectory, size: size, launchSettings: launchSettings,
      settings: settings, inputLength: launch.input.count)
    let frames = ScreenMessage.launch(request).frames + ScreenMessage.input(launch.input).frames
    guard frames.allSatisfy({ $0.payload.count <= Frame.payloadLimit }) else {
      throw Refusal.launchFailed(errno: E2BIG)
    }
    connection.send(frames)
  }

  func open(_ id: TerminalID, settings: TerminalSettings, isVisible: Bool) {
    connection.send(ScreenMessage.open(id).frames)
    apply(settings)
    setVisible(isVisible)
  }

  func write(_ input: [UInt8]) { send { _ in .input(input) } }
  func resize(_ size: TerminalSize) { send { _ in .resize(size) } }
  func apply(_ settings: TerminalSettings) { send { _ in .apply(settings) } }
  func setVisible(_ isVisible: Bool) { send { _ in .setVisible(isVisible) } }
  func clear() { send { _ in .clear } }
  func reset() { send { _ in .reset } }
  func stop() { send { _ in .stop } }

  func close() {
    dispatchPrecondition(condition: .onQueue(.main))
    hasEnded = true
    sendRequestsBeforeAttach()
    connection.close()
  }

  func startScreen(onMessage: @escaping (HostMessage) -> Void) {
    receiveQueue.async { [self] in
      onScreenMessage = onMessage
      awaitsScreen = true
    }
  }

  func requestScreen(size: TerminalSize?, as encoding: ScreenEncoding? = nil) {
    receiveQueue.async { [self] in awaitsScreen = true }
    send { .requestScreen(size: size, encoding: encoding ?? $0) }
  }

  func stopScreen(completion: @escaping () -> Void) {
    receiveQueue.async { [self] in
      onScreenMessage = nil
      awaitsScreen = false
      if let unshownExit { finish(with: unshownExit) }
      DispatchQueue.main.async(execute: completion)
    }
  }

  private func send(_ request: @escaping Request) {
    lock.withLock {
      if requestsBeforeAttach == nil {
        connection.send(request(readableEncoding).frames)
      } else {
        requestsBeforeAttach?.append(request)
      }
    }
  }

  private func sendRequestsBeforeAttach() {
    lock.withLock {
      requestsBeforeAttach?.forEach { connection.send($0(readableEncoding).frames) }
      requestsBeforeAttach = nil
    }
  }

  private func receive(_ frame: Frame) {
    guard let message = HostMessage(frame) else { return }
    switch message {
    case .hello(let commit, _):
      if let commit, commit == TerminalSettings.ghosttyCommit {
        lock.withLock { readableEncoding = .snapshot }
      }
    case .attached:
      isAttached = true
      sendRequestsBeforeAttach()
    case .refused(let refusal): report(.refused(refusal))
    case .unsupported:
      if !isAttached { report(.refused(.unknown)) }
    case .state(let state):
      if let title = state.title { report(.title(title)) }
      report(.workingDirectory(state.workingDirectory))
    case .title(let title): report(.title(title))
    case .workingDirectory(let path): report(.workingDirectory(path))
    case .screenEnd: awaitsScreen = false
    case .exited(let exit):
      unshownExit = exit
      if !awaitsScreen { finish(with: exit) }
      return
    case .snapshot, .output, .passwordInput, .swapRefused: break
    }
    onScreenMessage?(message)
    if case .screenEnd = message, let unshownExit { finish(with: unshownExit) }
  }

  private func receiveEnd() {
    if let unshownExit { finish(with: unshownExit) } else { report(.disconnected) }
  }

  private func finish(with exit: ShellExit) {
    if let onScreenMessage {
      unshownExit = nil
      onScreenMessage(.exited(exit))
    }
    report(.exited(exit))
  }

  private func report(_ event: Event) {
    DispatchQueue.main.async { [self] in
      guard !hasEnded else { return }
      hasEnded = event.isLast
      onEvent(event)
    }
  }
}
