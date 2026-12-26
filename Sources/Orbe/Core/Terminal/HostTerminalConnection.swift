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
  private let sendQueue = DispatchQueue(label: "dev.orbe.host-terminal.send", qos: .userInitiated)
  private let connection: FramedConnection
  private let onEvent: (Event) -> Void
  private var hasEnded = false
  private var isAttached = false
  private var onScreenMessage: ((HostMessage) -> Void)?
  private var awaitsScreen = false
  private var unshownExit: ShellExit?
  private var readableEncoding = ScreenEncoding.vt
  private var requestsBeforeAttach: [Request]? = []

  init(descriptor: Int32, onEvent: @escaping (Event) -> Void) {
    self.onEvent = onEvent
    connection = FramedConnection(
      descriptor: descriptor, receiveQueue: receiveQueue, sendQueue: sendQueue)
    connection.begin(
      onFrame: { [weak self] in self?.receive($0) },
      onClose: { [weak self] in self?.receiveEnd() })
  }

  deinit {
    connection.close()
  }

  func launch(
    _ launch: ShellLaunch, as id: TerminalID, size: TerminalSize,
    launchSettings: TerminalLaunchSettings, settings: TerminalSettings
  ) throws {
    let request = LaunchRequest(
      id: id, arguments: launch.arguments, environment: launch.environment,
      workingDirectory: launch.workingDirectory, size: size, launchSettings: launchSettings,
      settings: settings)
    let frames = ScreenMessage.launch(request).frames
    guard frames.allSatisfy({ $0.payload.count <= Frame.payloadLimit }) else {
      throw Refusal.launchFailed(errno: E2BIG)
    }
    connection.send(frames)
    write(launch.input)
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
    connection.close()
  }

  func startScreen(size: TerminalSize?, onMessage: @escaping (HostMessage) -> Void) {
    receiveQueue.async { [self] in
      onScreenMessage = onMessage
      requestScreen(size: size)
    }
  }

  func requestScreen(size: TerminalSize?, as encoding: ScreenEncoding? = nil) {
    dispatchPrecondition(condition: .onQueue(receiveQueue))
    awaitsScreen = true
    send { .requestScreen(size: size, encoding: encoding ?? $0) }
  }

  func stopScreen(completion: @escaping () -> Void) {
    receiveQueue.async { [self] in
      onScreenMessage = nil
      DispatchQueue.main.async(execute: completion)
    }
  }

  private func send(_ request: @escaping Request) {
    sendQueue.async { [self] in
      if requestsBeforeAttach == nil {
        connection.send(request(readableEncoding).frames)
      } else {
        requestsBeforeAttach?.append(request)
      }
    }
  }

  private func sendRequestsBeforeAttach() {
    sendQueue.async { [self] in
      let requests = requestsBeforeAttach ?? []
      requestsBeforeAttach = nil
      requests.forEach { connection.send($0(readableEncoding).frames) }
    }
  }

  private func receive(_ frame: Frame) {
    guard let message = HostMessage(frame) else { return }
    switch message {
    case .hello(let commit):
      if let commit, commit == TerminalSettings.ghosttyCommit {
        sendQueue.async { [self] in readableEncoding = .snapshot }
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
    case .snapshotEnd, .output: awaitsScreen = false
    case .exited(let exit):
      unshownExit = exit
      if !awaitsScreen { finish(with: exit) }
      return
    case .snapshot, .passwordInput: break
    }
    onScreenMessage?(message)
  }

  private func receiveEnd() {
    // 画面を求める前に終わった端末では、端末ホストは、終了の後に最後の画面を送り、送り終えると接続を閉じる。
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
