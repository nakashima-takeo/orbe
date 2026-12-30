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

  private enum StepAfterInput {
    case send(TerminalInputQueue.ControlInput)
    case leave(() -> Void)
  }

  let connection: HostTerminalConnection
  var onRestore: ((_ matchesSize: Bool) -> Void)?
  private let staysOpenAfterExit: Bool
  private var surface: GhosttySurface?
  private var snapshot: [UInt8] = []
  private var isReadingPassword = false
  private let lock = NSLock()
  private var arguments: [[UInt8]] = []
  private var stage = Stage.awaitingAttach
  private var hasRequestedScreen = false
  private var awaitsSize = true
  private var size: TerminalSize?
  private var hasResizedSinceRequest = false
  private var acceptsInput = true
  private var stepsAfterInput: [StepAfterInput] = []

  init(_ connection: HostTerminalConnection, staysOpenAfterExit: Bool) {
    self.connection = connection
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
    if lock.withLock({ acceptsInput || !stepsAfterInput.isEmpty }) { connection.write(input) }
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
    connection.stopScreen { [self] in
      surface = nil
      snapshot = []
      // 入力を渡し終える前に surface を破棄すると、渡し終えた知らせは届かない。
      while takeStepAfterInput() {}
    }
  }

  func awaitAttach() {
    lock.withLock {
      guard stage != .stopped else { return }
      stage = .awaitingAttach
      hasRequestedScreen = false
    }
  }

  func leave(completion: @escaping () -> Void) {
    let leave = { [self] in
      // 離れると伝えずに閉じると、端末ホストは、映し終えていない画面が原因で落ちたとみなし、その画面を捨てる。
      lock.withLock {
        if stage != .stopped, hasRequestedScreen { connection.leave() }
        stage = .stopped
      }
      stop()
      completion()
    }
    if !waitForInput(before: .leave(leave)) { leave() }
  }

  func send(_ input: TerminalInputQueue.ControlInput) {
    if !waitForInput(before: .send(input)) { connection.send(input) }
  }

  // surface は、受けた入力を、自分のスレッドで後から write に渡す。
  private func waitForInput(before step: StepAfterInput) -> Bool {
    guard let surface, lock.withLock({ stage != .stopped }) else { return false }
    lock.withLock { stepsAfterInput.append(step) }
    surface.flushInput()
    return true
  }

  // surface のロックの中から呼ばれるので、surface の関数を呼ばず、待たない。main を経ると、次の打鍵が先に届く。
  func endInput() { _ = takeStepAfterInput() }

  private func takeStepAfterInput() -> Bool {
    let step = lock.withLock { stepsAfterInput.isEmpty ? nil : stepsAfterInput.removeFirst() }
    switch step {
    case .send(let input): connection.send(input)
    case .leave(let leave): DispatchQueue.main.async(execute: leave)
    case nil: return false
    }
    return true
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
    hasRequestedScreen = true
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
      let matchesSize = snapshot.isEmpty ? finishVTScreen() : restore(surface) ? true : nil
      if let matchesSize {
        DispatchQueue.main.async { [weak self] in self?.onRestore?(matchesSize) }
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
      .listedTerminal, .terminalListEnd, .swapRefused, .atPrompt, .reports, .ending:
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
  // 端末ホストと同じ大きさで読んだかを返す。求めた後に大きさが変わっていれば nil。
  private func finishVTScreen() -> Bool? {
    lock.withLock {
      if size == nil {
        if stage == .requested { stage = .awaitingSize }
        return false
      }
      return hasResizedSinceRequest ? nil : true
    }
  }

  private func requestScreenAgain() {
    lock.withLock {
      if stage == .requested { requestScreen(as: .vt) }
    }
  }

  private func finish(_ surface: ghostty_surface_t, with exit: ShellExit) {
    snapshot = []
    let copies = lock.withLock { arguments }.map { argument in
      (argument + [0]).withUnsafeBytes { strdup($0.bindMemory(to: CChar.self).baseAddress!) }
    }
    defer { copies.forEach { free($0) } }
    ghostty_surface_process_exit(
      surface, exit.status.exitCode, UInt64(max(0, exit.runtime / .milliseconds(1))),
      copies.map { UnsafePointer($0) } + [nil], staysOpenAfterExit)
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
