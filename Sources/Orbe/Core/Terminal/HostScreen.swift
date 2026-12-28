import Foundation
import GhosttyKit
import OrbeTerminalCore
import OrbeTerminalWire

final class HostScreen {
  private enum Stage {
    case awaitingAttach
    case awaitingSize
    case requested
    case stopped
  }

  let connection: HostTerminalConnection
  var onRestore: (() -> Void)?
  private let staysOpenAfterExit: Bool
  private var surface: GhosttySurface?
  private var snapshot: [UInt8] = []
  private var isReadingPassword = false
  private let lock = NSLock()
  private var arguments: [[UInt8]]
  private var stage = Stage.awaitingAttach
  private var awaitsSize = true
  private var size: TerminalSize?
  private var hasResizedSinceRequest = false
  private var acceptsInput = true
  private var hasExited = false
  private let inputEnd = UUID().uuidString
  private var onInputEnd: (() -> Void)?

  init(
    _ connection: HostTerminalConnection, arguments: [[UInt8]], staysOpenAfterExit: Bool
  ) {
    self.connection = connection
    self.arguments = arguments
    self.staysOpenAfterExit = staysOpenAfterExit
  }

  func start(_ surface: GhosttySurface, awaitsSize: Bool = true) {
    self.surface = surface
    lock.withLock { self.awaitsSize = awaitsSize }
    connection.startScreen { [self] in receive($0) }
  }

  func setArguments(_ arguments: [[UInt8]]) { lock.withLock { self.arguments = arguments } }
  func setAcceptsInput(_ accepts: Bool) { lock.withLock { acceptsInput = accepts } }

  // surface のロックの中から呼ばれるので、surface の関数を呼ばず、待たない。
  func write(_ input: [UInt8]) {
    if input.elementsEqual(inputEnd.utf8) { return endInput() }
    if lock.withLock({ acceptsInput || onInputEnd != nil }) { connection.write(input) }
  }

  // surface のロックの中から呼ばれるので、surface の関数を呼ばず、待たない。
  func resize(_ size: TerminalSize) {
    lock.withLock {
      self.size = size
      hasResizedSinceRequest = true
      switch stage {
      case .awaitingSize: requestScreen()
      case .requested: connection.resize(size)
      case .awaitingAttach, .stopped: break
      }
    }
  }

  func stop() {
    lock.withLock { stage = .stopped }
    // surface の破棄は main で行う。受け取りが止まるのを main で待つと、main の処理を待っている surface とデッドロックする。
    connection.stopScreen { [self] in surface = nil }
  }

  func leave(completion: @escaping () -> Void) {
    connection.onEvent = nil
    finishInput { [self] in
      // 映し終えたと答えずに閉じると、端末ホストは、画面が原因で落ちたとみなし、その画面を捨てる。
      lock.withLock {
        if stage == .requested { connection.confirmScreen() }
        stage = .stopped
      }
      stop()
      completion()
    }
  }

  // surface は、受けた入力を自分のスレッドで順に書き出す。印が書き出されたら、それより前の入力は、接続に渡し終えている。
  private func finishInput(completion: @escaping () -> Void) {
    guard let surface else { return completion() }
    let isWriting = lock.withLock {
      if !hasExited { onInputEnd = completion }
      return !hasExited
    }
    if isWriting { surface.markInputEnd(with: inputEnd) } else { completion() }
  }

  // 起動の応答より前の大きさは伝えない。伝えると、シェルが起動した直後に、古い大きさで描き直す。
  private func requestFirstScreen() {
    lock.withLock {
      guard stage != .stopped else { return }
      if size == nil, awaitsSize { stage = .awaitingSize } else { requestScreen() }
    }
  }

  private func requestScreen(as encoding: ScreenEncoding? = nil) {
    stage = .requested
    hasResizedSinceRequest = false
    connection.requestScreen(size: size, as: encoding)
  }

  private func receive(_ message: HostMessage) {
    guard let surface = surface?.ptr else { return }
    switch message {
    case .state(let state):
      snapshot = []
      isReadingPassword = state.isReadingPassword
    case .snapshot(let bytes): snapshot += bytes
    case .screenEnd:
      let isSnapshot = !snapshot.isEmpty
      if !isSnapshot { requestAgainOnceSized() }
      if isSnapshot ? restore(surface) : isShownInItsSize {
        DispatchQueue.main.async { [weak self] in self?.onRestore?() }
      } else {
        requestScreenAgain()
      }
      // VT 形式の書き出しの先頭にある端末の初期化は、surface のこの状態も消す。
      ghostty_surface_set_password_input(surface, isReadingPassword)
    case .output(let bytes):
      bytes.withUnsafeBytes {
        ghostty_surface_process_output(
          surface, $0.bindMemory(to: CChar.self).baseAddress, UInt($0.count))
      }
    case .passwordInput(let isReading): ghostty_surface_set_password_input(surface, isReading)
    case .exited(let exit): finish(surface, with: exit)
    case .attached: requestFirstScreen()
    case .hello, .unsupported, .refused, .title, .workingDirectory, .text, .textEnd,
      .listedTerminal, .terminalListEnd, .swapRefused, .atPrompt, .reports:
      break
    }
  }

  private func restore(_ surface: ghostty_surface_t) -> Bool {
    defer { snapshot = [] }
    return snapshot.withUnsafeBytes {
      ghostty_surface_restore_snapshot(
        surface, $0.bindMemory(to: CChar.self).baseAddress, UInt($0.count))
    }
  }

  // VT 形式の書き出しは、端末ホストと違う大きさの surface が読むと、行とカーソルの位置がずれる。
  private var isShownInItsSize: Bool { lock.withLock { !hasResizedSinceRequest } }

  private func requestAgainOnceSized() {
    lock.withLock {
      if stage == .requested, size == nil { stage = .awaitingSize }
    }
  }

  private func requestScreenAgain() {
    lock.withLock {
      if stage == .requested { requestScreen(as: .vt) }
    }
  }

  private func endInput() {
    let onInputEnd = lock.withLock {
      defer { self.onInputEnd = nil }
      return self.onInputEnd
    }
    if let onInputEnd { DispatchQueue.main.async(execute: onInputEnd) }
  }

  private func finish(_ surface: ghostty_surface_t, with exit: ShellExit) {
    let copies = lock.withLock { arguments }.map { argument in
      (argument + [0]).withUnsafeBytes { strdup($0.bindMemory(to: CChar.self).baseAddress!) }
    }
    defer { copies.forEach { free($0) } }
    ghostty_surface_process_exit(
      surface, exit.status.exitCode, UInt64(max(0, exit.runtime / .milliseconds(1))),
      copies.map { UnsafePointer($0) } + [nil], staysOpenAfterExit)
    // surface は、終わった後の入力を書き出さない。
    lock.withLock { hasExited = true }
    endInput()
  }
}

extension ShellExit.Status {
  fileprivate var exitCode: UInt32 {
    switch self {
    case .code(let code): UInt32(bitPattern: code)
    case .signal(let signal): UInt32(bitPattern: 128 &+ signal)
    }
  }
}
