import Foundation
import GhosttyVt
import OrbeTerminalCore
import OrbeTerminalWire
import os

final class TerminalConnection: TerminalReceiver, @unchecked Sendable {
  private enum Answer {
    case state, screen
  }

  let descriptor: Int32
  private let server: TerminalHostServer
  private let lifetime: HostLifetime
  private let now: @Sendable () -> FrameQueue.Instant
  private let queue: DispatchQueue
  private let connection: FramedConnection
  private var terminal: HostedTerminal?
  private var role: TerminalViewer.Role?
  private var launch: (request: LaunchRequest, input: [UInt8])?
  private var pasted: [UInt8] = []
  private var encoding = ScreenEncoding.vt
  private var unsent = FrameQueue()
  private var isSending = false
  private var isLagging = false
  private var awaitedAnswer: Answer?
  private var hasScreen = false
  private var isHidden = false
  private var exit: ShellExit?
  private var hasSentExit = false

  init(
    descriptor: Int32, server: TerminalHostServer, lifetime: HostLifetime,
    now: @escaping @Sendable () -> FrameQueue.Instant
  ) {
    self.descriptor = descriptor
    self.server = server
    self.lifetime = lifetime
    self.now = now
    queue = DispatchQueue(label: "dev.orbe.terminal-connection", qos: .userInitiated)
    connection = FramedConnection(descriptor: descriptor, receiveQueue: queue, sendQueue: queue)
  }

  func begin() {
    // 届いた要求も queue で処理するので、この処理の中で積む名乗りは、どの応答よりも先になる。
    queue.async { [self] in
      connection.begin(
        onFrame: { [self] in handle($0) },
        onDrain: { [self] in
          isSending = false
          unsent.finishSending(at: now())
          sendNext()
        },
        onClose: { [self] in
          terminal?.detach(self)
          terminal = nil
          server.connectionClosed(self)
        })
      reply(.hello(ghosttyCommit: Self.ghosttyCommit, executable: server.executable))
    }
  }

  func receive(_ update: HostedTerminal.Update) {
    queue.async { [self] in handle(update) }
  }

  // 頼まれた後に相手が切れても、接続を開いたまま引き継げるよう、読み取りだけを止める。
  func suspend() -> Bool {
    queue.sync { terminal == nil && launch == nil && connection.suspendReceiving() }
  }

  func resume() {
    connection.resumeReceiving()
  }

  func closeIfAdditional() {
    queue.async { [self] in
      if isAdditional { connection.close() }
    }
  }

  private var isAdditional: Bool { role.map { $0 != .main } ?? false }

  func refuseSwap(_ failure: HostSwap.Failure) {
    HostInstance.log.warning(
      "terminal host swap refused: \(failure.logPublicSummary, privacy: .public)")
    queue.async { [self] in reply(.swapRefused(reason: failure.reason)) }
  }

  // 戻った直後にプロセスが終わることがあるので、書き込むまで待つ。相手が受け取るのは待たない。
  func announceEnding() {
    queue.sync { connection.send(HostMessage.ending.frames) }
    queue.sync {}
  }

  static var ghosttyCommit: String? {
    var commit = GhosttyString()
    guard ghostty_build_info(GHOSTTY_BUILD_INFO_VERSION_BUILD, &commit) == GHOSTTY_SUCCESS,
      commit.len > 0
    else { return nil }
    return String(
      bytes: UnsafeBufferPointer(start: commit.ptr, count: commit.len), encoding: .utf8)
  }

  private func handle(_ frame: Frame) {
    switch ScreenMessage(frame) {
    case .launch(let request) where terminal == nil && launch == nil:
      launch = (request, [])
      launchAfterInput()
    case .open(let id) where terminal == nil && launch == nil:
      bind(as: .main) { () throws(Refusal) in try server.terminal(id) }
    case .view(let id, let name, let owner) where terminal == nil && launch == nil:
      bind(as: .additional(name: name, owner: owner)) { () throws(Refusal) in
        try server.terminal(id)
      }
    case .takeControl: terminal?.takeControl(for: self)
    case .gridReceived: terminal?.gridReceived(by: self)
    case .requestScreen(let size, let encoding, let historyRows):
      requestScreen(as: encoding, historyRows: historyRows, size: size)
    case .input(let bytes):
      terminal?.write(bytes, from: self)
      launch?.input += bytes
      launchAfterInput()
    case .key(let press): terminal?.press(press, from: self)
    case .paste(let text): if role != nil { pasted += text }
    case .pasteEnd:
      terminal?.paste(pasted, from: self)
      pasted = []
    case .resize(let size): terminal?.resize(size, from: self)
    case .apply(let settings): terminal?.apply(settings, from: self)
    case .setVisible(let isVisible): setVisible(isVisible)
    case .clear: terminal?.clear(from: self)
    case .reset: terminal?.reset(from: self)
    case .stop: terminal?.stop(from: self)
    case .readText(let scrollback): readText(scrollback: scrollback)
    case .listTerminals:
      reply(server.runningTerminals().map { .listedTerminal($0) } + [.terminalListEnd])
    case .discardInput(let owner):
      server.discardInput(of: owner, notifying: queue) { [self] in
        reply(.inputDiscarded(owner: owner))
      }
    case .stopHost: lifetime.stop()
    case .swapHost(let executable) where terminal == nil && launch == nil:
      server.swap(to: HostExecutable(path: executable), requestedBy: self)
    case .screenShown: terminal?.screenShown(by: self)
    case .keep(let value): terminal?.keep(value, from: self)
    case .reportsApplied: terminal?.removeAppliedReports(from: self)
    case .leave: terminal?.leave(self)
    case .launch, .open, .view, .swapHost, nil:
      reply(.unsupported(kind: frame.kind))
    }
  }

  private func launchAfterInput() {
    guard let launch, launch.input.count >= launch.request.inputLength else { return }
    self.launch = nil
    bind(as: .main) { () throws(Refusal) in
      try server.launch(launch.request, input: launch.input)
    }
  }

  private func bind(
    as role: TerminalViewer.Role, _ find: () throws(Refusal) -> HostedTerminal
  ) {
    do throws(Refusal) {
      let terminal = try find()
      self.terminal = terminal
      self.role = role
      unsent.limit = role == .main ? .main : .additional
      // 返事を見た側が別の接続から捨てるように求めても、この画面に届くように、先に付ける。
      terminal.attach(self, as: role)
      reply(.attached)
    } catch {
      reply(.refused(error))
    }
  }

  private func setVisible(_ isVisible: Bool) {
    terminal?.setVisible(isVisible, from: self)
    guard isAdditional else { return }
    isHidden = !isVisible
    if isHidden { hasScreen = false }
    sendNext()
  }

  private func readText(scrollback: Bool) {
    terminal?.readText(scrollback: scrollback, from: self) { [self] text in
      queue.async { [self] in reply([.text(Array(text.utf8)), .textEnd]) }
    }
  }

  private func requestScreen(
    as encoding: ScreenEncoding, historyRows: Int? = nil, size: TerminalSize?
  ) {
    guard let terminal else { return }
    self.encoding = encoding
    awaitedAnswer = .screen
    terminal.sendScreen(as: encoding, historyRows: historyRows, size: size, to: self)
  }

  private func handle(_ update: HostedTerminal.Update) {
    switch update {
    case .state(let state):
      isLagging = false
      if awaitedAnswer == .state { awaitedAnswer = nil }
      append(.state(state))
    case .screen(let state, let encoding, let bytes):
      isLagging = false
      awaitedAnswer = nil
      hasScreen = !isHidden
      unsent.append(
        HostMessage.state(state).frames + Self.frames(of: bytes, as: encoding), as: .screen,
        at: now())
    case .grid(let grid, let requiresFit):
      if requiresFit {
        isLagging = false
        awaitedAnswer = nil
        hasScreen = false
      }
      unsent.append(HostMessage.grid(grid).frames, as: .reply, at: now())
    case .output(let bytes): append(.output(bytes))
    case .event(.title(let title)): append(.title(title))
    case .event(.workingDirectory(let path)): append(.workingDirectory(path))
    case .event(.passwordInput(let isReading)): append(.passwordInput(isReading))
    case .event(.atPrompt(let isAtPrompt)): append(.atPrompt(isAtPrompt))
    case .event(.exited(let exit)): self.exit = exit
    case .reports(let reports):
      unsent.append(HostMessage.reports(reports).frames, as: .reply, at: now())
    case .replaced: connection.close()
    }
    sendNext()
  }

  private static func frames(of screen: [UInt8], as encoding: ScreenEncoding) -> [Frame] {
    let content: HostMessage =
      switch encoding {
      case .snapshot: .snapshot(screen)
      case .vt: .output(screen)
      }
    return content.frames + HostMessage.screenEnd.frames
  }

  private func reply(_ message: HostMessage) {
    reply([message])
  }

  private func reply(_ messages: [HostMessage]) {
    unsent.append(messages.flatMap(\.frames), as: .reply, at: now())
    sendNext()
  }

  private func append(_ message: HostMessage) {
    guard !isLagging else { return }
    unsent.append(message.frames, as: .backlog, at: now())
    dropExcessBacklog()
  }

  private func dropExcessBacklog() {
    if unsent.dropExcessBacklog(at: now()) { isLagging = true }
  }

  private func sendNext() {
    guard !isSending else { return }
    dropExcessBacklog()
    if let next = unsent.popFirst() {
      send([next.frame])
    } else if awaitedAnswer != nil {
      return
    } else if isLagging {
      restoreLatest()
    } else if let exit, !hasSentExit, !lifetime.isEnding {
      hasSentExit = true
      send(HostMessage.exited(exit).frames)
    } else if hasSentExit, hasScreen || isHidden {
      connection.close()
    }
  }

  private func send(_ frames: [Frame]) {
    isSending = true
    connection.send(frames)
  }

  private func restoreLatest() {
    if hasScreen {
      requestScreen(as: encoding, size: nil)
    } else {
      awaitedAnswer = .state
      terminal?.sendState(to: self)
    }
  }
}
