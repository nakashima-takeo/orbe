import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

final class HostTerminal: TabTerminal {
  var onEvent: ((TerminalEvent) -> Void)?
  var onStatusChange: (() -> Void)?
  private(set) var status = TerminalStatus.available

  private var id: TerminalID
  private let terminals: HostTerminals
  private let connection = HostTerminalConnection()
  private let inputs: TerminalInputQueue
  private var stage = Stage.idle
  private var screen: HostScreen?
  private var surface: GhosttySurface?
  private var arguments: [[UInt8]] = []
  private var needsScreen = false
  private var awaitsState = false
  private var wait = HostWait()
  private let textReader: HostTextReader

  init(_ id: TerminalID, in terminals: HostTerminals) {
    self.id = id
    self.terminals = terminals
    inputs = TerminalInputQueue(connection, handling: .discard)
    textReader = HostTextReader(connection, limit: terminals.responseLimit)
    connection.onEvent = { [weak self] in self?.receive($0) }
    connection.onClose = { [weak self] in self?.connectionClosed() }
  }

  deinit { close() }

  var isAwaitingStart = false {
    didSet { if isAwaitingStart != oldValue { updateStatus() } }
  }

  var acceptsInput: Bool {
    stage.acceptsInput(isAwaitingStart: isAwaitingStart, canReachHost: terminals.canReachHost)
  }

  var hasRunningShell: Bool { stage.hasRunningShell }

  var isCatchingUp: Bool { hasRunningShell && awaitsState }

  var needsConfirmQuit: Bool {
    guard hasRunningShell else { return false }
    if let surface, !needsScreen { return surface.needsConfirmQuit }
    return terminals.settings.needsConfirmClose(isAtPrompt: connection.isAtPrompt)
  }

  func start(_ launch: TerminalLaunch) {
    guard case .idle = stage else { return }
    defer { isAwaitingStart = false }
    let content = launch.withGhosttyLaunch(in: Ghostty.shared.app) {
      (launch: ShellLaunch($0), title: $0.initialTitle)
    }
    guard let (launch, title) = content else { return failLaunch(.unreadableInput) }
    if let title = terminals.settings.title ?? title { reportLater(.title(title)) }
    arguments = launch.arguments
    screen?.setArguments(arguments)
    enter(.awaitingHost(launch))
    connectLater()
  }

  func reconnect(to terminal: RunningTerminal) {
    guard case .idle = stage else { return }
    defer { isAwaitingStart = false }
    id = terminal.id
    needsScreen = surface != nil
    if let title = terminals.settings.title { reportLater(.title(title)) }
    enter(.detached)
    connectLater()
  }

  func keep(_ value: Data) { connection.keep(value) }

  func paste(_ text: String) { inputs.accept(control: .text(text)) }
  func press(_ key: TerminalKeyPress) { inputs.accept(control: .key(key)) }
  func discardHeldInputs() { inputs.discardHeld() }

  func readText(scrollback: Bool, completion: @escaping (String?) -> Void) {
    guard readsHostScreen else {
      return completion(surface?.readText(scrollback: scrollback) ?? "")
    }
    textReader.read(scrollback: scrollback, sendsNow: stage.isAttached, completion: completion)
  }

  func makeSurface(in view: SurfaceView) -> GhosttySurface? {
    guard surface == nil, stage.canShowScreen else { return nil }
    let hasReportedExit = stage.isEnded
    let screen = HostScreen(
      connection, staysOpenAfterExit: hasReportedExit || terminals.settings.staysOpenAfterExit)
    guard let surface = GhosttySurface(screen, inputs: inputs, in: view) else { return nil }
    surface.onEvent = { [weak self] event in
      if case .exitedStayingOpen = event, hasReportedExit { return }
      self?.onEvent?(event)
    }
    surface.onSizeInWindow = { [weak terminals] in terminals?.sizeInWindow = $0 }
    screen.setArguments(arguments)
    screen.onRestore = { [weak self] in self?.screenRestored() }
    screen.start(surface)
    needsScreen = stage.hasRequestedShell
    self.screen = screen
    self.surface = surface
    if case .running = stage { awaitResponse() }
    updateStatus()
    return surface
  }

  func recover() { terminals.recover(from: status) }

  func close() {
    if case .closed = stage { return }
    terminals.remove(self)
    switch stage {
    case .running where surface != nil: terminals.stopShell(id, takingOver: connection)
    case .launching, .reattaching, .running: terminals.stopShell(id, over: connection)
    case .detached:
      terminals.stopShell(id)
      connection.close()
    default: connection.close()
    }
    screen?.stop()
    stage = .closed
    leaveHostScreen()
    screen = nil
    surface = nil
  }

  func connect() {
    switch stage {
    case .awaitingHost(let launch): requestLaunch(launch)
    case .detached: reattach()
    default: break
    }
  }

  func loseHost() -> Bool {
    wait.hostWasReplaced()
    switch stage {
    // 一覧を待つ間の入力は、前から動いているシェルに宛てたもの。
    case .idle:
      discardHeldInputs()
      return false
    case .launching(let launch) where terminals.canReachHost && connection.abandonLaunch():
      enter(.awaitingHost(launch))
      return false
    case .awaitingHost where !terminals.canReachHost,
      .launching, .detached, .reattaching, .running:
      lose()
      return true
    default:
      leaveHostScreen()
      return false
    }
  }

  func freeze() {
    stopReceiving()
    enter(.quitting)
  }

  func leave(completion: @escaping @Sendable () -> Void) {
    connection.onEvent = nil
    surface?.onEvent = nil
    let close = { [connection] in connection.closeAfterSending(completion: completion) }
    // 先に状態を変えると、surface がまだ渡していない直前の入力を捨てることがある。
    if let screen { screen.leave(completion: close) } else { close() }
    leaveHostScreen()
    enter(.quitting)
  }

  func apply(_ settings: HostTerminalSettings, insteadOf previous: HostTerminalSettings) {
    switch stage {
    case .idle, .closed: return
    case .launching, .reattaching, .running: connection.apply(settings.whileRunning)
    default: break
    }
    if let title = settings.title, title != previous.title { reportLater(.title(title)) }
  }

  func updateStatus() {
    trackWaiting()
    screen?.setAcceptsInput(acceptsInput)
    inputs.handling = inputHandling
    let current = currentStatus
    guard current != status else { return }
    status = current
    onStatusChange?()
  }

  private var isWaiting: Bool {
    switch stage {
    case .idle: isAwaitingStart
    case .awaitingHost, .launching, .detached, .reattaching: true
    case .running: needsScreen
    case .lost, .ended, .launchFailed, .quitting, .closed: false
    }
  }

  private func awaitResponse() {
    wait.requestedAt = .now()
    updateStatusLater(after: terminals.responseLimit)
  }

  private func enter(_ next: Stage) {
    stage = next
    if case .detached = next { awaitsState = true }
    terminals.checkCaughtUp()
    switch next {
    case .awaitingHost, .detached: wait.requestedAt = nil
    case .launching, .reattaching: awaitResponse()
    case .running where isWaiting: awaitResponse()
    default: break
    }
    updateStatus()
  }

  // 表示しながら開くタブでは、start の後に画面の部品ができ、その大きさが決まる。その大きさで起動を頼むため、main の次の run loop に回す。
  private func connectLater() {
    DispatchQueue.main.async { [weak self] in self?.connect() }
  }

  private func requestLaunch(_ launch: ShellLaunch) {
    guard let socket = openSocket() else { return }
    do throws(Refusal) {
      try connection.launch(
        launch, as: id, size: surface?.gridSize ?? terminals.sizeWithoutScreen,
        settings: terminals.settings, over: socket)
      enter(.launching(launch))
    } catch {
      failLaunch(.rejected(reason: error.reason))
    }
  }

  private func reattach() {
    guard let socket = openSocket() else { return }
    screen?.awaitAttach()
    connection.open(
      id, settings: terminals.settings.whileRunning, isVisible: surface?.isVisible ?? false,
      over: socket)
    enter(.reattaching)
  }

  private func openSocket() -> Int32? {
    terminals.openSocket(orRetry: { [weak self] in self?.connect() })
  }

  private func receive(_ event: HostTerminalConnection.Event) {
    switch (event, stage) {
    case (.attached, _):
      textReader.sendAll()
      wait.wasCut = false
      enter(.running)
    // 同じ番号の前のシェルが動いている間は、idInUse で拒否する。止めても終わらないシェルもある。
    case (.refused(.idInUse), .launching(let launch)):
      if wait.isNumberInUse(beyond: terminals.responseLimit) {
        failLaunch(.rejected(reason: Refusal.idInUse.reason))
      } else {
        relaunchLater(launch)
      }
    // 終わる途中の端末ホストは、起動を ECANCELED で拒否する。
    case (.refused(.launchFailed(errno: ECANCELED)), .launching(let launch)),
      (.disconnected, .launching(let launch)):
      relaunchLater(launch)
    case (.refused, .reattaching):
      lose()
      terminals.onLost?(false)
    case (.refused(let refusal), _): failLaunch(.rejected(reason: refusal.reason))
    case (.disconnected, _):
      if case .running = stage { wait.wasCut = true }
      needsScreen = surface != nil
      enter(.detached)
      terminals.retryLater { [weak self] in self?.connect() }
    case (.exited(let exit), _): end(exit)
    case (.title(let title), _):
      if terminals.settings.title == nil { onEvent?(.title(title)) }
    case (.workingDirectory(let path), _): onEvent?(.pwd(path))
    case (.reports(let reports), _):
      // 受け取る側がいないときに答えると、端末ホストが、反映されていない報告を消す。
      guard let onEvent else { return }
      onEvent(.agentReports(reports))
      connection.confirmReports()
    case (.caughtUp, _):
      awaitsState = false
      terminals.checkCaughtUp()
    }
  }

  private func relaunchLater(_ launch: ShellLaunch) {
    _ = connection.abandonLaunch()
    enter(.awaitingHost(launch))
    terminals.retryLater { [weak self] in self?.connect() }
  }

  private func screenRestored() {
    needsScreen = false
    updateStatus()
  }

  private func end(_ exit: ShellExit) {
    enter(.ended)
    if surface == nil {
      onEvent?(terminals.settings.staysOpen(after: exit) ? .exitedStayingOpen : .closeRequested)
    } else if !needsScreen {
      leaveHostScreen()
    }
  }

  // 終わった端末は端末ホストに残らないので、接続が切れると、画面の文字はもう届かない。
  private func connectionClosed() {
    if stage.isEnded { leaveHostScreen() }
  }

  private func lose() {
    stopReceiving()
    enter(.lost)
  }

  private func failLaunch(_ failure: TerminalStatus.LaunchFailure) {
    stopReceiving()
    enter(.launchFailed(failure))
    (screen, surface) = (nil, nil)
  }

  private func stopReceiving() {
    connection.close()
    screen?.stop()
    leaveHostScreen()
  }

  private func leaveHostScreen() {
    needsScreen = false
    textReader.answerAll { stage.isEnded ? surface?.readText(scrollback: $0) ?? "" : nil }
  }

  // 知らせは、端末への呼び出しの外で届ける。
  private func reportLater(_ event: TerminalEvent) {
    DispatchQueue.main.async { [weak self] in self?.onEvent?(event) }
  }

  private func updateStatusLater(after delay: DispatchTimeInterval) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.updateStatus() }
  }
}

extension HostTerminal {
  private var readsHostScreen: Bool {
    (surface == nil || needsScreen) && stage.hasRequestedShell
      && (!stage.isEnded || connection.isOpen)
  }

  private var inputHandling: TerminalInputQueue.Handling {
    switch stage {
    case .idle, .awaitingHost: acceptsInput ? .hold : .discard
    case .launching, .detached, .reattaching: .hold
    case .running: needsScreen ? .hold : .pass
    case .ended: .passToEndedScreen
    case .lost, .launchFailed, .quitting, .closed: .discard
    }
  }

  private var currentStatus: TerminalStatus {
    switch stage {
    case .lost: .lost
    case .launchFailed(let failure): .launchFailed(failure)
    case .idle, .awaitingHost, .launching: isWaiting ? statusBeforeRunning : .available
    default: isWaiting ? statusWhileWaiting : .available
    }
  }

  private var statusBeforeRunning: TerminalStatus {
    switch terminals.hostState {
    case .connecting(isUnresponsive: true): notResponding
    case .connecting, .connected: statusWhileWaiting
    case .stopped: .hostStopped
    case .launchFailed(let failure): .hostLaunchFailed(failure)
    case .ended: .available
    }
  }

  private var statusWhileWaiting: TerminalStatus {
    wait.isUnanswered(after: terminals.responseLimit) ? notResponding : wait.status
  }

  private var notResponding: TerminalStatus {
    .notResponding(hasRunningShells: terminals.hasRunningShells)
  }

  private func trackWaiting() {
    if !isWaiting {
      wait = HostWait()
    } else if wait.begin() {
      updateStatusLater(after: HostWait.noticeDelay)
    }
  }
}
