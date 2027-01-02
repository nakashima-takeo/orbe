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
    case beginKeystroke
    case endKeystroke
    case confirmGrid(attachment: Int)
    case resumeReceiving(DispatchSemaphore)

    var needsInput: Bool {
      switch self {
      case .send, .leave: true
      case .beginKeystroke, .endKeystroke, .confirmGrid, .resumeReceiving: false
      }
    }
  }

  let connection: HostTerminalConnection
  var onRestore: (() -> Void)?
  private let staysOpenAfterExit: Bool
  private let afterHistoryDelay: (@escaping () -> Void) -> Void
  private let resumeLimit: DispatchTimeInterval
  private var surface: GhosttySurface?
  private var snapshot: [UInt8] = []
  private var gathered: [UInt8]?
  private var isReadingPassword = false
  private let lock = NSLock()
  private var arguments: [[UInt8]] = []
  private var stage = Stage.awaitingAttach
  private var attachment = 0
  private var hasRequestedScreen = false
  private var size: TerminalSize?
  private var hasResizedSinceRequest = false
  private var acceptsInput = true
  private var stepsAfterInput: [StepAfterInput] = []
  private var sharing = ScreenSharing()
  private var screenCount = 0

  init(
    _ connection: HostTerminalConnection, staysOpenAfterExit: Bool,
    afterHistoryDelay: @escaping (@escaping () -> Void) -> Void = HostScreen.afterHistoryDelay,
    resumeLimit: DispatchTimeInterval = HostScreen.resumeLimit
  ) {
    self.connection = connection
    self.resumeLimit = resumeLimit
    self.staysOpenAfterExit = staysOpenAfterExit
    self.afterHistoryDelay = afterHistoryDelay
  }

  func start(_ surface: GhosttySurface) {
    self.surface = surface
    connection.startScreen { [self] in receive($0) }
  }

  func setArguments(_ arguments: [[UInt8]]) { lock.withLock { self.arguments = arguments } }
  func setAcceptsInput(_ accepts: Bool) { lock.withLock { acceptsInput = accepts } }

  // surface のロックの中から呼ばれるので、surface の関数を呼ばず、待たない。
  // 操作中でも引き継ぐ。ほかの画面が引き継いだ知らせが届く前に打った文字を、端末ホストが捨てないようにする。
  func write(_ input: [UInt8]) {
    lock.withLock {
      guard acceptsInput || stepsAfterInput.contains(where: \.needsInput) else { return }
      if sharing.isTyped(input) { connection.takeControl() }
      connection.write(input)
    }
  }

  // surface のロックの中から呼ばれるので、surface の関数を呼ばず、待たない。
  // プロンプトでの消去は、surface が改ページをシェルへ書く。打鍵の入力ではない。
  func clear() {
    lock.withLock { sharing.isInKeystroke = false }
    connection.clear()
  }

  // surface のロックの中から呼ばれるので、surface の関数を呼ばず、待たない。
  func resize(_ size: TerminalSize) {
    lock.withLock {
      self.size = size
      hasResizedSinceRequest = true
      sharing.resized(to: size)
      if sharing.isShared { return advance() }
      switch stage {
      case .awaitingSize: requestScreen()
      case .requested: connection.resize(size)
      case .awaitingAttach, .stopped: break
      }
    }
    DispatchQueue.main.async { [weak self] in self?.surface?.reportSize() }
  }

  func stop() {
    lock.withLock { stage = .stopped }
    // surface の破棄は main で行う。受け取りが止まるのを main で待つと、main の処理を待っている surface とデッドロックする。
    connection.stopScreen { [self] in
      surface = nil
      snapshot = []
      gathered = nil
      // 入力を渡し終える前に surface を破棄すると、渡し終えた知らせは届かない。
      while takeStepAfterInput() {}
    }
  }

  func awaitAttach() {
    lock.withLock {
      guard stage != .stopped else { return }
      stage = .awaitingAttach
      attachment += 1
      hasRequestedScreen = false
      sharing = ScreenSharing()
    }
    surface?.endViewing()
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
    case .beginKeystroke: lock.withLock { sharing.isInKeystroke = true }
    case .endKeystroke: lock.withLock { sharing.isInKeystroke = false }
    case .confirmGrid(let attachment): confirmGrid(in: attachment)
    case .resumeReceiving(let hasApplied): hasApplied.signal()
    case nil: return false
    }
    return true
  }

  // つなぎ直した後に返すと、端末ホストは、新しい接続の最初の知らせより前に打った文字を捨てる。
  private func confirmGrid(in attachment: Int) {
    lock.withLock {
      if stage != .stopped, attachment == self.attachment { connection.gridReceived() }
    }
  }

  // 起動の応答より前の大きさは伝えない。伝えると、シェルが起動した直後に、古い大きさで描き直す。
  private func requestFirstScreen() {
    lock.withLock {
      guard stage != .stopped else { return }
      guard sharing.isShared else { return requestScreen() }
      stage = .requested
      sharing.needScreen()
      advance()
    }
  }

  private func requestScreen(_ request: ScreenSharing.ScreenRequest = .init()) {
    guard let size else { return stage = .awaitingSize }
    stage = .requested
    hasRequestedScreen = true
    hasResizedSinceRequest = false
    sharing.requested(request)
    connection.requestScreen(size: size, as: request.encoding, historyRows: request.historyRows)
  }

  private func receive(_ message: HostMessage) {
    guard let surface = surface?.ptr else { return }
    switch message {
    case .state(let state):
      snapshot = []
      gathered = lock.withLock { sharing.gathersScreen } ? [] : nil
      isReadingPassword = state.isReadingPassword
    case .snapshot(let bytes): snapshot += bytes
    case .screenEnd:
      if let gathered, !gathered.isEmpty { process(gathered, on: surface) }
      gathered = nil
      let isIntact = snapshot.isEmpty ? isVTScreenIntact : restore(surface)
      if isIntact { DispatchQueue.main.async { [weak self] in self?.onRestore?() } }
      screenEnded(isIntact: isIntact)
      // VT 形式の書き出しの先頭にある端末の初期化は、surface のこの状態も消す。
      ghostty_surface_set_password_input(surface, isReadingPassword)
    case .output(let bytes):
      if gathered == nil { process(bytes, on: surface) } else { gathered? += bytes }
    case .passwordInput(let isReading): ghostty_surface_set_password_input(surface, isReading)
    case .exited(let exit): finish(surface, with: exit)
    case .attached: requestFirstScreen()
    case .grid(let grid): follow(grid)
    case .hello, .unsupported, .refused, .title, .workingDirectory, .text, .textEnd,
      .listedTerminal, .terminalListEnd, .swapRefused, .atPrompt, .reports, .ending,
      .inputDiscarded:
      break
    }
  }

  private func process(_ output: [UInt8], on surface: ghostty_surface_t) {
    output.withUnsafeBytes {
      ghostty_surface_process_output(
        surface, $0.bindMemory(to: CChar.self).baseAddress, UInt($0.count))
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
  private var isVTScreenIntact: Bool { lock.withLock { !hasResizedSinceRequest } }

  private func screenEnded(isIntact: Bool) {
    lock.withLock {
      screenCount += 1
      let lacksHistory = sharing.screenEnded(isIntact: isIntact)
      if sharing.isShared {
        advance()
      } else if !isIntact, stage == .requested {
        requestScreen(.init(encoding: .vt))
      }
      if lacksHistory { requestHistoryLater() }
    }
  }

  private func finish(_ surface: ghostty_surface_t, with exit: ShellExit) {
    snapshot = []
    let copies = lock.withLock { arguments }.map { argument in
      (argument + [0]).withUnsafeBytes { strdup($0.bindMemory(to: CChar.self).baseAddress!) }
    }
    defer { copies.forEach { free($0) } }
    ghostty_surface_process_exit(
      surface, exit.status.exitCode, exit.runtimeInMilliseconds,
      copies.map { UnsafePointer($0) } + [nil], staysOpenAfterExit)
  }
}

extension HostScreen {
  var isControlVacant: Bool { lock.withLock { sharing.isControlVacant } }
  var isReclaimingControl: Bool { lock.withLock { sharing.isReclaimingControl } }

  // ほかの画面があると知らないうちは、引き継ぎを送らない。画面が 1 つのときの通信は変わらない。
  func writingTypedInput(_ body: () -> Void) {
    guard connection.isAdditionalScreen || lock.withLock({ sharing.isShared }) else {
      return body()
    }
    _ = waitForInput(before: .beginKeystroke)
    body()
    _ = waitForInput(before: .endKeystroke)
  }

  // 端末ホストは、隠れている追加の画面に出力を送らない。表示に戻したときは、画面を求め直す。
  func setVisible(_ isVisible: Bool) {
    connection.setVisible(isVisible)
    guard isVisible else { return }
    lock.withLock {
      guard sharing.isAdditional else { return }
      sharing.needScreen()
      advance()
    }
  }

  // 端末の大きさは、surface のスレッドが後から変える。途中の大きさでは画面を求めない。
  func fit(reclaimsControl: Bool = false, _ body: () -> TerminalSize) {
    lock.withLock { sharing.beginFitting() }
    let final = body()
    lock.withLock {
      sharing.endFitting(at: final, size: size, reclaimsControl: reclaimsControl)
      advance()
    }
  }

  // 知らせより前の出力は前の状態で、後の出力は新しい状態で扱う。クリップボードの可否は、main と surface のスレッドの両方が見る。
  private func follow(_ grid: TerminalGrid) {
    let isMain = !connection.isAdditionalScreen
    let (isNew, unconfirmed) = lock.withLock { () -> (Bool, Int?) in
      guard stage != .stopped else { return (false, nil) }
      let unconfirmed = isMain && !sharing.isShared ? attachment : nil
      let isNew = sharing.receive(grid, isAdditional: !isMain, size: size)
      if stage == .awaitingSize {
        stage = .requested
        sharing.needScreen()
      }
      if isNew { sharing.beginFitting() } else { advance() }
      return (isNew, unconfirmed)
    }
    guard isNew else { return }
    let hasApplied = DispatchSemaphore(value: 0)
    let isApplying = DispatchQueue.main.sync {
      guard let surface, lock.withLock({ stage != .stopped && sharing.grid == grid })
      else { return false }
      Ghostty.shared.tick()
      if grid.isInControl {
        surface.endViewing()
      } else {
        surface.view(columns: grid.columns, rows: grid.rows)
      }
      fit { surface.gridSize }
      if let unconfirmed { _ = waitForInput(before: .confirmGrid(attachment: unconfirmed)) }
      return waitForInput(before: .resumeReceiving(hasApplied))
    }
    if isApplying { _ = hasApplied.wait(timeout: .now() + resumeLimit) }
  }

  private func advance() {
    guard stage == .requested, sharing.isShared else { return }
    if sharing.needsScreen { connection.awaitScreen() }
    guard let size else { return }
    switch sharing.nextStep(at: size) {
    case .requestScreen(let request): requestScreen(request)
    case .resize: connection.resize(size)
    case nil: break
    }
  }

  private func requestHistoryLater() {
    let count = screenCount
    afterHistoryDelay { [weak self] in self?.requestHistory(ifNoScreenSince: count) }
  }

  // 異常終了した surface のスレッドは、知らせを返さない。
  static let resumeLimit = DispatchTimeInterval.seconds(2)

  static func afterHistoryDelay(_ work: @escaping () -> Void) {
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3, execute: work)
  }

  private func requestHistory(ifNoScreenSince count: Int) {
    lock.withLock {
      guard count == screenCount else { return }
      sharing.needHistory()
      advance()
    }
  }
}

extension ShellExit {
  var runtimeInMilliseconds: UInt64 { UInt64(max(0, runtime / .milliseconds(1))) }
}

extension ShellExit.Status {
  fileprivate var exitCode: UInt32 {
    switch self {
    case .code(let code): UInt32(bitPattern: code)
    case .signal(let signal): UInt32(bitPattern: 128 &+ signal)
    }
  }
}
