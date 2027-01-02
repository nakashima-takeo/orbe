import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

final class HostTerminalConnection: @unchecked Sendable {
  enum Event: Equatable {
    case attached
    case refused(Refusal)
    case title(String)
    case workingDirectory(String)
    case reports([TerminalReport])
    case caughtUp
    case exited(ShellExit)
    case disconnected

    var isLast: Bool {
      switch self {
      case .refused, .exited, .disconnected: true
      case .attached, .title, .workingDirectory, .reports, .caughtUp: false
      }
    }
  }

  typealias Request = (ScreenEncoding) -> ScreenMessage

  private struct Received {
    var isAttached = false
    var text: [UInt8] = []
    var unshownExit: ShellExit?
    var grid: TerminalGrid?
  }

  private static let shownDelay = DispatchTimeInterval.seconds(1)

  private let receiveQueue = DispatchQueue(
    label: "dev.orbe.host-terminal.receive", qos: .userInitiated)
  var onEvent: ((Event) -> Void)?
  var onClose: (() -> Void)?
  private var hasEnded = false
  private var textReaders: [(String) -> Void] = []
  private var onScreenMessage: ((HostMessage) -> Void)?
  private var received = Received()
  private let lock = NSLock()
  private var awaitsScreen = false
  private var screenRevision = 0
  private var socket: FramedConnection?
  private var attempt = 0
  private var bindingKind: UInt8?
  private var readableEncoding = ScreenEncoding.vt
  private var requestsBeforeAttach: [Request]? = []
  private var settingsBeforeAttach: TerminalSettings?
  private var kept: Data?
  private var isKeptSent = false
  private var isShellAtPrompt = false
  private var hasExited = false
  private var isAdditional = false

  deinit { closeSocket() }

  func launch(
    _ launch: ShellLaunch, as id: TerminalID, size: TerminalSize, settings: HostTerminalSettings,
    over descriptor: Int32
  ) throws(Refusal) {
    let request = LaunchRequest(
      id: id, arguments: launch.arguments, environment: launch.environment,
      workingDirectory: launch.workingDirectory, size: size, launchSettings: settings.atLaunch,
      settings: settings.whileRunning, inputLength: launch.input.count)
    let frames = ScreenMessage.launch(request).frames + ScreenMessage.input(launch.input).frames
    guard launch.input.count <= LaunchRequest.inputLimit,
      frames.allSatisfy({ $0.payload.count <= Frame.payloadLimit })
    else {
      Darwin.close(descriptor)
      throw .launchFailed(errno: E2BIG)
    }
    // 応答を待って送ると、その前に Orbe が落ちたときに、値の無いシェルが端末ホストに残る。
    let keptFrames = lock.withLock {
      settingsBeforeAttach = nil
      isKeptSent = true
      return kept.map { ScreenMessage.keep($0).frames } ?? []
    }
    connect(descriptor, sending: frames + keptFrames)
  }

  func open(
    _ id: TerminalID, settings: TerminalSettings, isVisible: Bool, over descriptor: Int32
  ) {
    lock.withLock {
      settingsBeforeAttach = settings
      requestsBeforeAttach = [{ _ in .setVisible(isVisible) }]
      isKeptSent = false
    }
    connect(descriptor, sending: ScreenMessage.open(id).frames)
  }

  func view(_ id: TerminalID, name: String, isVisible: Bool, over descriptor: Int32) {
    lock.withLock {
      isAdditional = true
      settingsBeforeAttach = nil
      requestsBeforeAttach = [{ _ in .setVisible(isVisible) }]
      isKeptSent = true
    }
    connect(descriptor, sending: ScreenMessage.view(id, name: name).frames)
  }

  func apply(_ settings: TerminalSettings) {
    lock.withLock {
      if requestsBeforeAttach == nil {
        socket?.send(ScreenMessage.apply(settings).frames)
      } else {
        settingsBeforeAttach = settings
      }
    }
  }

  func keep(_ value: Data) {
    lock.withLock {
      kept = value
      isKeptSent = false
      if requestsBeforeAttach == nil { sendKept() }
    }
  }

  var isAtPrompt: Bool { lock.withLock { isShellAtPrompt } }

  var isOpen: Bool { lock.withLock { socket != nil } }

  var isAdditionalScreen: Bool { lock.withLock { isAdditional } }

  // 最後の画面が届くのを待たずに、終了が届いた時点で true になる。
  var hasShellEnded: Bool { lock.withLock { hasExited } }

  // 溜めた操作は、次に起動を頼む接続へ送るために残す。
  // 起動の応答は、main に届く前に溜めた操作を送り出す。その後は、頼み直すとコマンドを 2 度実行する。
  func abandonLaunch() -> Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    return lock.withLock {
      guard requestsBeforeAttach != nil else { return false }
      _ = replaceSocket(with: nil)
      return true
    }
  }

  func close() {
    dispatchPrecondition(condition: .onQueue(.main))
    hasEnded = true
    closeSocket()
  }

  func closeAfterSending(completion: @escaping @Sendable () -> Void) {
    dispatchPrecondition(condition: .onQueue(.main))
    hasEnded = true
    let socket = lock.withLock {
      sendRequestsBeforeAttach()
      defer { self.socket = nil }
      return self.socket
    }
    if let socket { socket.closeAfterSending(completion: completion) } else { completion() }
  }

  func startScreen(onMessage: @escaping (HostMessage) -> Void) {
    receiveQueue.async { [self] in
      onScreenMessage = onMessage
      lock.withLock { awaitsScreen = true }
      if received.isAttached {
        if let grid = received.grid { onMessage(.grid(grid)) }
        if received.grid != nil || !isAdditionalScreen { onMessage(.attached) }
      } else if let unshownExit = received.unshownExit {
        finish(with: unshownExit, in: lock.withLock { attempt })
      }
    }
  }

  func requestScreen(
    size: TerminalSize, as encoding: ScreenEncoding? = nil, historyRows: Int? = nil
  ) {
    lock.withLock {
      awaitsScreen = true
      screenRevision += 1
    }
    send { .requestScreen(size: size, encoding: encoding ?? $0, historyRows: historyRows) }
  }

  func stopScreen(completion: @escaping () -> Void) {
    receiveQueue.async { [self] in
      onScreenMessage = nil
      lock.withLock { awaitsScreen = false }
      if let unshownExit = received.unshownExit {
        finish(with: unshownExit, in: lock.withLock { attempt })
      }
      DispatchQueue.main.async(execute: completion)
    }
  }

  private func connect(_ descriptor: Int32, sending frames: [Frame]) {
    dispatchPrecondition(condition: .onQueue(.main))
    let socket = FramedConnection(
      descriptor: descriptor, receiveQueue: receiveQueue,
      sendQueue: DispatchQueue(label: "dev.orbe.host-terminal.send", qos: .userInitiated))
    let attempt = lock.withLock {
      bindingKind = frames.first?.kind
      return replaceSocket(with: socket)
    }
    hasEnded = false
    textReaders = []
    receiveQueue.async { [self] in
      lock.withLock {
        awaitsScreen = onScreenMessage != nil
        hasExited = false
      }
      received = Received()
    }
    socket.begin(
      onFrame: { [weak self] in self?.receive($0, in: attempt) },
      onClose: { [weak self] in self?.receiveEnd(of: attempt) })
    socket.send(frames)
  }

  private func replaceSocket(with next: FramedConnection?) -> Int {
    socket?.close()
    socket = next
    attempt += 1
    return attempt
  }

  private var isAwaitingScreen: Bool { lock.withLock { awaitsScreen } }

  private func isCurrent(_ attempt: Int) -> Bool { lock.withLock { attempt == self.attempt } }

  private func closeSocket() {
    lock.withLock {
      sendRequestsBeforeAttach()
      socket?.close()
      socket = nil
    }
  }

  func send(_ request: @escaping Request) {
    lock.withLock {
      if requestsBeforeAttach == nil {
        socket?.send(request(readableEncoding).frames)
      } else {
        requestsBeforeAttach?.append(request)
      }
    }
  }

  // 設定は、画面を求める操作より先に送る。VT 形式の書き出しは、送る時点の設定との差で作られる。
  private func sendRequestsBeforeAttach() {
    guard let requests = requestsBeforeAttach else { return }
    if let settingsBeforeAttach { socket?.send(ScreenMessage.apply(settingsBeforeAttach).frames) }
    settingsBeforeAttach = nil
    requests.forEach { socket?.send($0(readableEncoding).frames) }
    requestsBeforeAttach = nil
    sendKept()
  }

  private func sendKept() {
    guard let kept, !isKeptSent else { return }
    socket?.send(ScreenMessage.keep(kept).frames)
    isKeptSent = true
  }

  private func attach(in attempt: Int) -> Bool {
    lock.withLock {
      guard attempt == self.attempt else { return false }
      sendRequestsBeforeAttach()
      return true
    }
  }

  private func receive(_ frame: Frame, in attempt: Int) {
    guard isCurrent(attempt), let message = HostMessage(frame) else { return }
    switch message {
    case .hello(let commit, _):
      let isSameCommit = commit != nil && commit == TerminalSettings.ghosttyCommit
      lock.withLock { readableEncoding = isSameCommit ? .snapshot : .vt }
    case .attached:
      guard attach(in: attempt) else { return }
      received.isAttached = true
      report(.attached, in: attempt)
    case .refused(let refusal): report(.refused(refusal), in: attempt)
    case .unsupported(let kind):
      if !received.isAttached, kind == lock.withLock({ bindingKind }) {
        report(.refused(.unknown), in: attempt)
      }
    case .state(let state):
      lock.withLock {
        screenRevision += 1
        isShellAtPrompt = state.isAtPrompt
      }
      // タイトルを先に知らせると、タイトルの代わりに届く作業フォルダーのパスが、そのまま表示名になる。
      report(.workingDirectory(state.workingDirectory), in: attempt)
      if let title = state.title { report(.title(title), in: attempt) }
      report(.caughtUp, in: attempt)
    case .title(let title): report(.title(title), in: attempt)
    case .workingDirectory(let path): report(.workingDirectory(path), in: attempt)
    case .reports(let reports): report(.reports(reports), in: attempt)
    case .screenEnd: lock.withLock { awaitsScreen = false }
    case .exited(let exit):
      received.unshownExit = exit
      lock.withLock { hasExited = true }
      if !isAwaitingScreen { finish(with: exit, in: attempt) }
      return
    case .atPrompt(let isAtPrompt): lock.withLock { isShellAtPrompt = isAtPrompt }
    case .text(let bytes): received.text += bytes
    case .textEnd: reportText(in: attempt)
    case .snapshot, .output, .passwordInput, .listedTerminal, .terminalListEnd, .swapRefused,
      .ending, .grid, .inputDiscarded:
      break
    }
    pass(message)
    if case .screenEnd = message, !isAwaitingScreen {
      confirmScreenLater(in: attempt)
      if let unshownExit = received.unshownExit { finish(with: unshownExit, in: attempt) }
    }
  }

  // 戻した直後の描画で落ちたときも、端末ホストから見て「映し終えていない」になるように待つ。
  private func confirmScreenLater(in attempt: Int) {
    let revision = lock.withLock { screenRevision }
    receiveQueue.asyncAfter(deadline: .now() + Self.shownDelay) { [weak self] in
      guard let self, lock.withLock({ revision == self.screenRevision }), isCurrent(attempt)
      else { return }
      confirmScreen()
    }
  }

  private func receiveEnd(of attempt: Int) {
    let isCurrentEnd = lock.withLock {
      guard attempt == self.attempt else { return false }
      socket = nil
      return true
    }
    guard isCurrentEnd else { return }
    received.isAttached = false
    received.text = []
    if let unshownExit = received.unshownExit {
      finish(with: unshownExit, in: attempt)
    } else {
      report(.disconnected, in: attempt)
    }
    DispatchQueue.main.async { [self] in
      if isCurrent(attempt) { onClose?() }
    }
  }
}

extension HostTerminalConnection {
  // 求め直すと決まった画面が届くまで、終了を知らせない。
  func awaitScreen() { lock.withLock { awaitsScreen = true } }

  // 追加の画面は、端末の大きさに合わせてから画面を求める。大きさは、つながった知らせの後に届く。
  private func pass(_ message: HostMessage) {
    switch message {
    case .attached where isAdditionalScreen: break
    case .grid(let grid):
      let isFirst = received.grid == nil
      received.grid = grid
      onScreenMessage?(message)
      if isFirst, isAdditionalScreen { onScreenMessage?(.attached) }
    default: onScreenMessage?(message)
    }
  }

  private func finish(with exit: ShellExit, in attempt: Int) {
    if let onScreenMessage {
      received.unshownExit = nil
      onScreenMessage(.exited(exit))
    }
    report(.exited(exit), in: attempt)
  }

  private func reportText(in attempt: Int) {
    let read = String(bytes: received.text, encoding: .utf8) ?? ""
    received.text = []
    DispatchQueue.main.async { [self] in
      if isCurrent(attempt), !textReaders.isEmpty { textReaders.removeFirst()(read) }
    }
  }

  private func report(_ event: Event, in attempt: Int) {
    DispatchQueue.main.async { [self] in
      guard !hasEnded, isCurrent(attempt) else { return }
      hasEnded = event.isLast
      onEvent?(event)
    }
  }
}

extension HostTerminalConnection {
  private func confirmScreen() { send { _ in .screenShown } }

  // 返答には、どの要求への返答かが載らない。同じ接続では、頼んだ順に届く。
  func readText(scrollback: Bool, completion: @escaping (String) -> Void) {
    dispatchPrecondition(condition: .onQueue(.main))
    textReaders.append(completion)
    send { _ in .readText(scrollback: scrollback) }
  }
}
