import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import Synchronization

public final class HostedTerminal: @unchecked Sendable {
  private static let passwordCheckInterval = DispatchTimeInterval.milliseconds(200)
  private static let synchronizedOutputLimit = DispatchTimeInterval.seconds(1)

  private let queue = DispatchQueue(label: "dev.orbe.terminal", qos: .userInitiated)
  private var screen: TerminalScreen
  private let process: PtyProcess
  private let onEvent: @Sendable (Event) -> Void
  private var passwordCheck: DispatchSourceTimer?
  private var synchronizedOutputTimeout: DispatchSourceTimer?
  private var state: TerminalState { didSet { updateListed() } }
  private var kept: Data? { didSet { updateListed() } }
  // 一覧は、この端末のキューが詰まっていても答える。
  private let listed = Mutex<(state: TerminalState, kept: Data?)?>(nil)
  private var reports: UnappliedReports
  private var hasUnsentReports = false
  private var exit: ShellExit?
  private var receiver: (any TerminalReceiver)?
  private var requestedEncoding: ScreenEncoding?
  private var awaitsScreenShown = false

  public static func start(
    _ launch: ShellLaunch, size: TerminalSize, launchSettings: TerminalLaunchSettings,
    settings: TerminalSettings, onEvent: @escaping @Sendable (Event) -> Void
  ) throws -> HostedTerminal {
    let screen = try TerminalScreen(
      size: size, launchSettings: launchSettings, settings: settings,
      workingDirectory: launch.workingDirectory)
    let shell = try RunningShell.launch(launch, size: size)
    return HostedTerminal(
      shell: shell, screen: screen, title: nil, workingDirectory: "",
      kept: nil, reports: [], onEvent: onEvent)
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
      reports: handover.reports, onEvent: onEvent)
  }

  private init(
    shell: RunningShell, screen: TerminalScreen, title: String?, workingDirectory: String,
    kept: Data?, reports: [Data], onEvent: @escaping @Sendable (Event) -> Void
  ) {
    self.screen = screen
    self.kept = kept
    self.reports = UnappliedReports(reports)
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

  func write(_ input: [UInt8], from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in process.write(input) }
  }

  func resize(_ size: TerminalSize, from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in
      if exit == nil { changeSize(size) }
    }
  }

  func apply(_ settings: TerminalSettings, from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in
      // 同じ設定でも、付け直すと、プログラムが変えたカーソルの点滅が既定に戻る。
      if exit == nil, settings != screen.settings { screen.apply(settings) }
    }
  }

  func setVisible(_ isVisible: Bool, from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in changeVisibility(isVisible) }
  }

  func clear(from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in
      screen.clear()
      checkPrompt()
    }
  }

  func reset(from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in
      screen.reset()
      checkPrompt()
    }
  }

  func readText(
    scrollback: Bool, from sender: (any TerminalReceiver)? = nil,
    completion: @escaping @Sendable (String) -> Void
  ) {
    perform(for: sender) { [self] in completion(screen.text(scrollback: scrollback)) }
  }

  func stop(from sender: (any TerminalReceiver)? = nil) {
    perform(for: sender) { [self] in process.stop() }
  }

  func running(as id: TerminalID) -> RunningTerminal? {
    guard let (state, kept) = listed.withLock({ $0 }) else { return nil }
    return RunningTerminal(
      id: id, title: state.title, workingDirectory: state.workingDirectory, kept: kept)
  }

  func keep(_ value: Data, from receiver: any TerminalReceiver) {
    perform(for: receiver) { [self] in kept = value }
  }

  func addReport(_ report: Data, _ header: AgentHookReport.Header) {
    queue.async { [self] in
      guard process.isRunning, !isClearFromOtherShell(header) else { return }
      reports.append(report)
      deliverNextReport()
    }
  }

  func removeAppliedReports(from receiver: any TerminalReceiver) {
    perform(for: receiver) { [self] in reports.removeOldestDelivery() }
  }

  func reportsSent(by receiver: any TerminalReceiver) {
    perform(for: receiver) { [self] in
      hasUnsentReports = false
      deliverNextReport()
    }
  }

  func attach(_ receiver: any TerminalReceiver) {
    queue.async { [self] in
      self.receiver?.receive(.replaced)
      startSending(to: receiver)
      // 画面側は、状態が届いた時点で、残っていた報告をすべて受け取ったとみなす。
      send(reports.deliver())
      receiver.receive(.state(state))
      if let exit { receiver.receive(.event(.exited(exit))) }
    }
  }

  func detach(_ receiver: any TerminalReceiver, keepsScreen: Bool = false) {
    perform(for: receiver) { [self] in
      if keepsScreen { awaitsScreenShown = false }
      startSending(to: nil)
    }
  }

  func sendState(to receiver: any TerminalReceiver) {
    perform(for: receiver) { [self] in receiver.receive(.state(state)) }
  }

  func sendScreen(
    as encoding: ScreenEncoding, size: TerminalSize?, to receiver: any TerminalReceiver
  ) {
    perform(for: receiver) { [self] in
      if let size { changeSize(size) }
      requestedEncoding = encoding
      sendRequestedScreen()
    }
  }

  func screenShown(by receiver: any TerminalReceiver) {
    perform(for: receiver) { [self] in awaitsScreenShown = false }
  }

  // 端末を新しい接続に引き継いだ後に、前の接続から遅れて届いた操作を捨てる。sender が無いのは、端末ホスト自身の操作。
  private func perform(
    for sender: (any TerminalReceiver)?, _ operation: @escaping @Sendable () -> Void
  ) {
    queue.async { [self] in
      if sender == nil || sender === receiver { operation() }
    }
  }

  private func updateListed() {
    let current = process.isRunning ? (state: state, kept: kept) : nil
    listed.withLock { $0 = current }
  }

  private func startSending(to receiver: (any TerminalReceiver)?) {
    if awaitsScreenShown { discardContent() }
    awaitsScreenShown = false
    self.receiver = receiver
    reports.forgetDeliveries()
    hasUnsentReports = false
    screen.onOutput = nil
    requestedEncoding = nil
    changeVisibility(false)
  }

  // 画面側が受け取れない間に続けて届いても、送信待ちに積まない。
  private func deliverNextReport() {
    if receiver != nil, !hasUnsentReports { send(reports.deliver(upTo: 1)) }
  }

  private func send(_ reports: [Data]) {
    guard !reports.isEmpty else { return }
    hasUnsentReports = true
    receiver?.receive(.reports(reports))
  }

  // 前のシェルから遅れて届くと、再開した会話の ID を消す。ほかの状態は、シェルが替わっても動き続けるプログラムも報告する。
  private func isClearFromOtherShell(_ header: AgentHookReport.Header) -> Bool {
    header.state == AgentHookReport.clearedState && process.isOtherShell(header.shellId)
  }

  private func sendRequestedScreen() {
    guard let encoding = requestedEncoding else { return }
    var bytes = screen.encoded(as: encoding)
    if bytes == nil, exit != nil {
      cancelUnfinishedSequence()
      bytes = screen.encoded(as: encoding)
    }
    guard let bytes else { return }
    awaitsScreenShown = true
    requestedEncoding = nil
    receiver?.receive(.screen(state, encoding, bytes))
    screen.onOutput = { [unowned self] in receiver?.receive(.output(Array($0))) }
  }

  // 映し終える前に相手がいなくなったら、画面の中身が原因で落ちたとみなす。残すと、つなぎ直すたびに落ちる。
  private func discardContent() {
    guard process.isRunning,
      let screen = screen.withoutContent(
        shownTitle: state.title, workingDirectory: state.workingDirectory)
    else { return }
    screen.onEvent = self.screen.onEvent
    self.screen = screen
    checkPrompt()
  }

  private func cancelUnfinishedSequence() {
    let cancel: [UInt8] = [0x18]
    cancel.withUnsafeBytes(screen.process)
  }

  private func receive(_ output: UnsafeRawBufferPointer) {
    screen.process(output)
    checkPrompt()
    sendRequestedScreen()
  }

  private func changeSize(_ size: TerminalSize) {
    // 同じ大きさでも、ghostty は大きさを報告し、プログラムが始めた同期出力を打ち切る。
    guard size != screen.size else { return }
    // 大きさの報告（mode 2048）は、画面のコピーの大きさを変える途中で出る。PTY の大きさが変わる前に届くと、シェルは古い大きさを読む。
    try? process.holdingWrites {
      try screen.resize(size)
      process.resize(size)
    }
    checkPrompt()
  }

  private func changeVisibility(_ isVisible: Bool) {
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
    }
  }

  private func report(_ event: Event) {
    onEvent(event)
    receiver?.receive(.event(event))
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

  private func checkPrompt() {
    guard exit == nil, screen.isAtPrompt != state.isAtPrompt else { return }
    state.isAtPrompt.toggle()
    report(.atPrompt(state.isAtPrompt))
  }

  private func finish(_ exit: ShellExit) {
    self.exit = exit
    send(reports.deliver())
    reports = UnappliedReports()
    stopCheckingPassword()
    sendRequestedScreen()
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
      reports: reports.all, screen: copy)
  }
}
