import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import Synchronization

final class HostedTerminal: @unchecked Sendable {
  private static let passwordCheckInterval = DispatchTimeInterval.milliseconds(200)
  private static let synchronizedOutputLimit = DispatchTimeInterval.seconds(1)

  let queue = DispatchQueue(label: "dev.orbe.terminal", qos: .userInitiated)
  var screen: TerminalScreen
  let process: PtyProcess
  private let onEvent: @Sendable (Event) -> Void
  private var passwordCheck: DispatchSourceTimer?
  private var synchronizedOutputTimeout: DispatchSourceTimer?
  private(set) var state: TerminalState { didSet { updateListed() } }
  var kept: Data? { didSet { updateListed() } }
  // 一覧は、この端末のキューが詰まっていても答える。
  private let listed = Mutex<(state: TerminalState, kept: Data?)?>(nil)
  var reports: UnappliedReports
  private(set) var exit: ShellExit?
  var viewers = TerminalViewers()

  static func start(
    _ launch: ShellLaunch, size: TerminalSize, launchSettings: TerminalLaunchSettings,
    settings: TerminalSettings, onEvent: @escaping @Sendable (Event) -> Void
  ) throws -> HostedTerminal {
    let screen = try TerminalScreen(
      size: size, launchSettings: launchSettings, settings: settings,
      workingDirectory: launch.workingDirectory)
    let shell = try RunningShell.launch(launch, size: size)
    return HostedTerminal(
      shell: shell, screen: screen, title: nil, workingDirectory: "",
      kept: nil, reports: UnappliedReports(), onEvent: onEvent)
  }

  static func resume(
    _ handover: TerminalHandover, onEvent: @escaping @Sendable (Event) -> Void
  ) throws -> HostedTerminal {
    var withoutScreen = handover
    withoutScreen.screen = nil
    let screen =
      try (try? TerminalScreen(restoring: handover)) ?? TerminalScreen(restoring: withoutScreen)
    return HostedTerminal(
      shell: handover.shell, screen: screen, title: handover.title,
      workingDirectory: handover.workingDirectory, kept: handover.kept,
      reports: UnappliedReports(
        handover.reports, hasStatusToClear: handover.hasStatusToClear),
      onEvent: onEvent)
  }

  private init(
    shell: RunningShell, screen: TerminalScreen, title: String?, workingDirectory: String,
    kept: Data?, reports: UnappliedReports, onEvent: @escaping @Sendable (Event) -> Void
  ) {
    self.screen = screen
    self.kept = kept
    self.reports = reports
    self.onEvent = onEvent
    state = TerminalState(
      title: title, workingDirectory: workingDirectory, isReadingPassword: false,
      isAtPrompt: screen.isAtPrompt)
    process = PtyProcess(shell, queue: queue)
    updateListed()
    screen.onEvent = { [unowned self] in handle($0) }
    queue.async { [self] in
      limitSynchronizedOutput(self.screen.isSynchronizingOutput)
      process.begin(
        onOutput: { [self] in receive($0) },
        onRunningEnd: { [self] in updateListed() },
        onExit: { [self] in finish($0) })
    }
  }

  func running(as id: TerminalID) -> RunningTerminal? {
    guard let (state, kept) = listed.withLock({ $0 }) else { return nil }
    return RunningTerminal(
      id: id, title: state.title, workingDirectory: state.workingDirectory, kept: kept)
  }

  private func updateListed() {
    let current = process.isRunning ? (state: state, kept: kept) : nil
    listed.withLock { $0 = current }
  }

  private func receive(_ output: UnsafeRawBufferPointer) {
    screen.process(output)
    checkPrompt()
    sendMissingPrimaryScreens()
    sendRequestedScreens()
  }

  func changeSize(_ size: TerminalSize) {
    // 同じ大きさでも、ghostty は大きさを報告し、プログラムが始めた同期出力を打ち切る。
    guard size != screen.size else { return }
    // 大きさの報告（mode 2048）は、画面のコピーの大きさを変える途中で出る。PTY の大きさが変わる前に届くと、シェルは古い大きさを読む。
    try? process.holdingWrites {
      try screen.resize(size)
      process.resize(size)
    }
    checkPrompt()
  }

  func changeVisibility(_ isVisible: Bool) {
    screen.setVisible(isVisible)
    if isVisible { startCheckingPassword() } else { stopCheckingPassword() }
  }

  private func handle(_ event: TerminalScreen.Event) {
    switch event {
    case .reply(let bytes): process.reply(bytes)
    case .title(let title):
      state.title = title
      report(.title(title))
    case .workingDirectory(let path):
      state.workingDirectory = path
      report(.workingDirectory(path))
    case .synchronizedOutput(let isHeld): limitSynchronizedOutput(isHeld)
    case .programStatus(let status): add(.programStatus(status, receivedAt: Date()))
    case .commandEnd: add(.commandEnd(receivedAt: Date()))
    }
  }

  private func report(_ event: Event) {
    onEvent(event)
    viewers.send(event)
  }

  private func limitSynchronizedOutput(_ isHeld: Bool) {
    synchronizedOutputTimeout?.cancel()
    synchronizedOutputTimeout = nil
    guard isHeld else { return }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.setEventHandler { [weak self] in
      self?.screen.endSynchronizedOutput()
      self?.limitSynchronizedOutput(false)
    }
    timer.schedule(deadline: .now() + Self.synchronizedOutputLimit)
    timer.resume()
    synchronizedOutputTimeout = timer
  }

  private func startCheckingPassword() {
    guard passwordCheck == nil, exit == nil else { return }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.setEventHandler { [weak self] in self?.checkPassword() }
    timer.schedule(deadline: .now(), repeating: Self.passwordCheckInterval)
    timer.resume()
    passwordCheck = timer
  }

  private func stopCheckingPassword() {
    passwordCheck?.cancel()
    passwordCheck = nil
  }

  private func checkPassword() {
    guard process.isReadingPassword != state.isReadingPassword else { return }
    state.isReadingPassword.toggle()
    report(.passwordInput(state.isReadingPassword))
  }

  func checkPrompt() {
    guard exit == nil, screen.isAtPrompt != state.isAtPrompt else { return }
    state.isAtPrompt.toggle()
    report(.atPrompt(state.isAtPrompt))
  }

  private func finish(_ exit: ShellExit) {
    self.exit = exit
    send(reports.deliver())
    reports = UnappliedReports()
    stopCheckingPassword()
    sendRequestedScreens()
    report(.exited(exit))
  }
}

extension HostedTerminal {
  struct ScreenUnavailable: Error {}

  struct Suspended: Sendable {
    fileprivate let terminal: HostedTerminal

    var isReadyToHandOver: Bool {
      terminal.process.runningShell == nil || terminal.screen.isEncodable
    }

    func handover(
      _ id: TerminalID, as encoding: ScreenEncoding?
    ) throws(ScreenUnavailable) -> TerminalHandover? {
      try terminal.handover(id, as: encoding)
    }

    func resume() {
      terminal.queue.resume()
    }
  }

  // 出力の処理が期限までに終わらなければ、止めずに nil を返す。
  func suspend(until deadline: DispatchTime) -> Suspended? {
    let suspended = Suspended(terminal: self)
    let suspension = DispatchWorkItem { [queue] in queue.suspend() }
    queue.async(execute: suspension)
    guard suspension.wait(timeout: deadline) == .success else {
      // 期限の後に順番が来ても、queue は止まる。
      suspension.notify(queue: .global(qos: .userInitiated)) { suspended.resume() }
      return nil
    }
    return suspended
  }

  private func handover(
    _ id: TerminalID, as encoding: ScreenEncoding?
  ) throws(ScreenUnavailable) -> TerminalHandover? {
    guard let shell = process.runningShell else { return nil }
    var copy: TerminalHandover.Screen?
    if let encoding {
      guard let bytes = screen.encoded(as: encoding) else { throw ScreenUnavailable() }
      copy = .copied(encoding, Data(bytes))
    }
    return TerminalHandover(
      id: id, shell: shell, size: screen.size, launchSettings: screen.launchSettings,
      settings: screen.settings, title: state.title,
      isTitleSetByProgram: screen.title.isSetByProgram,
      workingDirectory: state.workingDirectory, kept: kept,
      reports: reports.all, hasStatusToClear: reports.hasStatusToClear, screen: copy)
  }
}
