import Foundation
import GhosttyVt
import OrbeTerminalCore
import OrbeTerminalWire
import os

final class TerminalConnection: TerminalReceiver, @unchecked Sendable {
  private static let backlogLimit = 64 * 1024 * 1024

  let descriptor: Int32
  private let server: TerminalHostServer
  private let lifetime: HostLifetime
  private let queue: DispatchQueue
  private let connection: FramedConnection
  private var terminal: HostedTerminal?
  private var launch: (request: LaunchRequest, input: [UInt8])?
  private var pasted: [UInt8] = []
  private var encoding: ScreenEncoding?
  private var unsent = FrameQueue()
  private var isSending = false
  private var isLagging = false
  private var awaitsTerminal = false
  private var hasScreen = false
  private var exit: ShellExit?
  private var hasSentExit = false

  init(descriptor: Int32, server: TerminalHostServer, lifetime: HostLifetime) {
    self.descriptor = descriptor
    self.server = server
    self.lifetime = lifetime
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
      bind { () throws(Refusal) in try server.terminal(id) }
    case .requestScreen(let size, let encoding):
      requestScreen(as: encoding, size: size)
    case .input(let bytes):
      terminal?.write(bytes, from: self)
      launch?.input += bytes
      launchAfterInput()
    case .key(let press): terminal?.press(press, from: self)
    case .paste(let text): if terminal != nil { pasted += text }
    case .pasteEnd:
      terminal?.paste(pasted, from: self)
      pasted = []
    case .resize(let size): terminal?.resize(size, from: self)
    case .apply(let settings): terminal?.apply(settings, from: self)
    case .setVisible(let isVisible): terminal?.setVisible(isVisible, from: self)
    case .clear: terminal?.clear(from: self)
    case .reset: terminal?.reset(from: self)
    case .stop: terminal?.stop(from: self)
    case .readText(let scrollback): readText(scrollback: scrollback)
    case .listTerminals:
      reply(server.runningTerminals().map { .listedTerminal($0) } + [.terminalListEnd])
    case .stopHost: lifetime.stop()
    case .swapHost(let executable) where terminal == nil && launch == nil:
      server.swap(to: HostExecutable(path: executable), requestedBy: self)
    case .screenShown: terminal?.screenShown(by: self)
    case .keep(let value): terminal?.keep(value, from: self)
    case .reportsApplied: terminal?.removeAppliedReports(from: self)
    case .leave: terminal?.detach(self, keepsScreen: true)
    case .launch, .open, .swapHost, nil:
      reply(.unsupported(kind: frame.kind))
    }
  }

  private func launchAfterInput() {
    guard let launch, launch.input.count >= launch.request.inputLength else { return }
    self.launch = nil
    bind { () throws(Refusal) in try server.launch(launch.request, input: launch.input) }
  }

  private func bind(_ find: () throws(Refusal) -> HostedTerminal) {
    do throws(Refusal) {
      let terminal = try find()
      self.terminal = terminal
      reply(.attached)
      terminal.attach(self)
    } catch {
      reply(.refused(error))
    }
  }

  private func readText(scrollback: Bool) {
    terminal?.readText(scrollback: scrollback, from: self) { [self] text in
      queue.async { [self] in reply([.text(Array(text.utf8)), .textEnd]) }
    }
  }

  private func requestScreen(as encoding: ScreenEncoding, size: TerminalSize?) {
    guard let terminal else { return }
    self.encoding = encoding
    awaitsTerminal = true
    terminal.sendScreen(as: encoding, size: size, to: self)
  }

  private func handle(_ update: HostedTerminal.Update) {
    switch update {
    case .state(let state):
      isLagging = false
      if encoding == nil { awaitsTerminal = false }
      append(.state(state))
    case .screen(let state, let encoding, let bytes):
      isLagging = false
      awaitsTerminal = false
      hasScreen = true
      unsent.append(
        HostMessage.state(state).frames + Self.frames(of: bytes, as: encoding), as: .reply)
    case .output(let bytes): append(.output(bytes))
    case .event(.title(let title)): append(.title(title))
    case .event(.workingDirectory(let path)): append(.workingDirectory(path))
    case .event(.passwordInput(let isReading)): append(.passwordInput(isReading))
    case .event(.atPrompt(let isAtPrompt)): append(.atPrompt(isAtPrompt))
    case .event(.exited(let exit)): self.exit = exit
    case .reports(let reports):
      unsent.append(HostMessage.reports(reports).frames, as: .reply)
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
    unsent.append(messages.flatMap(\.frames), as: .reply)
    sendNext()
  }

  private func append(_ message: HostMessage) {
    guard !isLagging else { return }
    unsent.append(message.frames, as: .backlog)
    if unsent.backlogSize > Self.backlogLimit {
      unsent.dropBacklog()
      isLagging = true
    }
  }

  private func sendNext() {
    guard !isSending else { return }
    if let next = unsent.popFirst() {
      send([next.frame])
    } else if awaitsTerminal {
      return
    } else if isLagging {
      restoreLatest()
    } else if let exit, !hasSentExit, !lifetime.isEnding {
      hasSentExit = true
      send(HostMessage.exited(exit).frames)
    } else if hasSentExit, hasScreen {
      connection.close()
    }
  }

  private func send(_ frames: [Frame]) {
    isSending = true
    connection.send(frames)
  }

  private func restoreLatest() {
    if let encoding {
      requestScreen(as: encoding, size: nil)
    } else {
      awaitsTerminal = true
      terminal?.sendState(to: self)
    }
  }
}

struct FrameQueue {
  enum Content {
    case reply, backlog
  }

  struct Element {
    let frame: Frame
    let content: Content

    var backlogSize: Int {
      content == .backlog ? frame.payload.count + FrameQueue.frameOverhead : 0
    }
  }

  // 中身の短い出力ばかりが溜まると、配列の管理に使うメモリのほうが中身より大きくなる。
  private static let frameOverhead = 64

  private var next: [Element] = []
  private var appended: [Element] = []
  private(set) var backlogSize = 0

  mutating func append(_ frames: [Frame], as content: Content) {
    let elements = frames.map { Element(frame: $0, content: content) }
    appended += elements
    backlogSize += elements.reduce(0) { $0 + $1.backlogSize }
  }

  mutating func popFirst() -> Element? {
    if next.isEmpty {
      next = appended.reversed()
      appended = []
    }
    guard let element = next.popLast() else { return nil }
    backlogSize -= element.backlogSize
    return element
  }

  mutating func dropBacklog() {
    next.removeAll { $0.content == .backlog }
    appended.removeAll { $0.content == .backlog }
    backlogSize = 0
  }
}
