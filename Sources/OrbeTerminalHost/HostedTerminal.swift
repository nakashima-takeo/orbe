import Dispatch
import OrbeTerminalCore

public final class HostedTerminal: @unchecked Sendable {
  public enum Event: Equatable, Sendable {
    case title(String)
    case workingDirectory(String)
    case passwordInput(Bool)
    case exited(ShellExit)
  }

  private static let passwordCheckInterval = DispatchTimeInterval.milliseconds(200)
  private static let synchronizedOutputLimit = DispatchTimeInterval.seconds(1)

  private let queue = DispatchQueue(label: "dev.orbe.terminal", qos: .userInitiated)
  private let screen: TerminalScreen
  private let process: PtyProcess
  private let onEvent: @Sendable (Event) -> Void
  private var passwordCheck: DispatchSourceTimer?
  private var synchronizedOutputTimeout: DispatchSourceTimer?
  private var isReadingPassword = false
  private var hasExited = false

  public static func start(
    _ launch: ShellLaunch, size: TerminalSize, launchSettings: TerminalLaunchSettings,
    settings: TerminalSettings, onEvent: @escaping @Sendable (Event) -> Void
  ) throws -> HostedTerminal {
    let screen = try TerminalScreen(
      size: size, launchSettings: launchSettings, settings: settings,
      workingDirectory: launch.workingDirectory)
    let shell = try RunningShell.launch(launch, size: size)
    return HostedTerminal(shell: shell, screen: screen, input: launch.input, onEvent: onEvent)
  }

  init(
    shell: RunningShell, screen: TerminalScreen, input: [UInt8],
    onEvent: @escaping @Sendable (Event) -> Void
  ) {
    self.screen = screen
    self.onEvent = onEvent
    process = PtyProcess(shell, queue: queue)
    screen.onEvent = { [unowned self] in handle($0) }
    queue.async { [self] in
      process.write(input)
      process.begin(
        onOutput: { [self] in self.screen.process($0) },
        onExit: { [self] in finish($0) })
    }
  }

  public func write(_ input: [UInt8]) {
    queue.async { [self] in process.write(input) }
  }

  public func resize(_ size: TerminalSize) {
    queue.async { [self] in
      // 大きさの報告（mode 2048）は、画面のコピーの大きさを変える途中で出る。PTY の大きさが変わる前に届くと、シェルは古い大きさを読む。
      try? process.holdingWrites {
        try screen.resize(size)
        process.resize(size)
      }
    }
  }

  public func apply(_ settings: TerminalSettings) {
    queue.async { [self] in screen.apply(settings) }
  }

  public func setVisible(_ isVisible: Bool) {
    queue.async { [self] in
      screen.setVisible(isVisible)
      if isVisible { startCheckingPassword() } else { stopCheckingPassword() }
    }
  }

  public func clear() {
    queue.async { [self] in screen.clear() }
  }

  public func reset() {
    queue.async { [self] in screen.reset() }
  }

  public func readText(scrollback: Bool, completion: @escaping @Sendable (String) -> Void) {
    queue.async { [self] in completion(screen.text(scrollback: scrollback)) }
  }

  public func copyScreen(
    as encoding: ScreenEncoding, completion: @escaping @Sendable ([UInt8]?) -> Void
  ) {
    queue.async { [self] in completion(screen.encoded(as: encoding)) }
  }

  public func stop() {
    queue.async { [self] in process.stop() }
  }

  private func handle(_ event: TerminalScreen.Event) {
    switch event {
    case .reply(let bytes): process.reply(bytes)
    case .title(let title): onEvent(.title(title))
    case .workingDirectory(let path): onEvent(.workingDirectory(path))
    case .synchronizedOutput(let isHeld): limitSynchronizedOutput(isHeld)
    }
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
    guard passwordCheck == nil, !hasExited else { return }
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
    guard process.isReadingPassword != isReadingPassword else { return }
    isReadingPassword.toggle()
    onEvent(.passwordInput(isReadingPassword))
  }

  private func finish(_ exit: ShellExit) {
    hasExited = true
    stopCheckingPassword()
    onEvent(.exited(exit))
  }
}
