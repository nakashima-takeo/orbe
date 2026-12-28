import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

final class HostTerminal: TabTerminal {
  private enum Stage {
    case idle
    case awaitingHost(ShellLaunch)
    case launching(ShellLaunch)
    case detached
    case reattaching
    case running
    case lost
    case ended
    case launchFailed(TerminalStatus.LaunchFailure)
    case closed
  }

  private static let noticeDelay = DispatchTimeInterval.seconds(1)

  var onEvent: ((TerminalEvent) -> Void)?
  var onStatusChange: (() -> Void)?
  private(set) var status = TerminalStatus.available

  private var id: TerminalID
  private let terminals: HostTerminals
  private let connection = HostTerminalConnection()
  private var stage = Stage.idle
  private var screen: HostScreen?
  private var surface: GhosttySurface?
  private var needsScreen = false
  private var wasCut = false
  private var unavailableSince: DispatchTime?
  private var requestedAt: DispatchTime?
  private var textRequests: [(scrollback: Bool, completion: (String) -> Void)] = []

  init(_ id: TerminalID, in terminals: HostTerminals) {
    self.id = id
    self.terminals = terminals
    connection.onEvent = { [weak self] in self?.receive($0) }
    connection.onText = { [weak self] in self?.answerTextRequest(with: $0) }
  }

  deinit { close() }

  var acceptsInput: Bool {
    switch stage {
    case .idle, .awaitingHost: surface != nil && terminals.canReachHost
    case .launching, .detached, .reattaching, .running: true
    case .lost, .ended, .launchFailed, .closed: false
    }
  }

  var hasRunningShell: Bool {
    switch stage {
    case .detached, .reattaching, .running: true
    default: false
    }
  }

  var needsConfirmQuit: Bool {
    guard hasRunningShell else { return false }
    guard needsScreen else { return surface?.needsConfirmQuit == true }
    switch terminals.settings.closeConfirmation {
    case .never: return false
    case .unlessAtPrompt: return !connection.isAtPrompt
    case .always: return true
    }
  }

  func start(_ launch: TerminalLaunch) {
    guard case .idle = stage else { return }
    let content = launch.withGhosttyLaunch(in: Ghostty.shared.app) {
      (launch: ShellLaunch($0), title: $0.initialTitle)
    }
    guard let (launch, title) = content else { return enter(.launchFailed(.unreadableInput)) }
    if let title = terminals.settings.title ?? title { reportLater(.title(title)) }
    enter(.awaitingHost(launch))
    connectLater()
  }

  func reconnect(to terminal: RunningTerminal) {
    guard case .idle = stage else { return }
    id = terminal.id
    needsScreen = true
    if let title = terminals.settings.title { reportLater(.title(title)) }
    enter(.detached)
    connectLater()
  }

  func keep(_ value: Data) { connection.keep(value) }

  func paste(_ text: String) {
    if acceptsInput { surface?.paste(text) }
  }

  func press(_ key: SurfaceKeyInput) {
    if acceptsInput { surface?.press(key) }
  }

  func readText(scrollback: Bool, completion: @escaping (String) -> Void) {
    guard needsScreen else {
      return completion(surface?.readText(scrollback: scrollback) ?? "")
    }
    textRequests.append((scrollback, completion))
    switch stage {
    case .running, .ended: connection.readText(scrollback: scrollback)
    default: break
    }
  }

  func makeSurface(in view: SurfaceView) -> GhosttySurface? {
    guard surface == nil, canShowScreen else { return nil }
    let screen = HostScreen(
      connection, arguments: [], staysOpenAfterExit: terminals.settings.staysOpenAfterExit)
    guard let surface = GhosttySurface(screen, in: view) else { return nil }
    surface.onEvent = { [weak self] in self?.onEvent?($0) }
    screen.onRestore = { [weak self] in self?.screenRestored() }
    // ウィンドウに載せない画面は、大きさが決まらないまま使う。
    screen.start(surface, awaitsSize: view.window != nil)
    self.screen = screen
    self.surface = surface
    if case .running = stage { awaitResponse() }
    updateStatus()
    connectLater()
    return surface
  }

  func recover() { terminals.recover(from: status) }

  func close() {
    guard !isClosed else { return }
    terminals.remove(self)
    switch stage {
    case .launching, .reattaching, .running: terminals.stopShell(id, over: connection)
    case .detached:
      terminals.stopShell(id)
      connection.close()
    default: connection.close()
    }
    screen?.stop()
    leaveHostScreen()
    stage = .closed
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
    switch stage {
    case .launching(let launch) where connection.abandonLaunch():
      enter(.awaitingHost(launch))
      return false
    case .launching, .detached, .reattaching, .running:
      lose()
      return true
    default:
      leaveHostScreen()
      return false
    }
  }

  func freeze() {
    stopReceiving()
    enter(.ended)
  }

  func leave(completion: @escaping @Sendable () -> Void) {
    let close = { [connection] in connection.closeAfterSending(completion: completion) }
    if let screen { screen.leave(completion: close) } else { close() }
    leaveHostScreen()
    enter(.ended)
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
    surface?.inputHandling = inputHandling
    let current = currentStatus
    guard current != status else { return }
    status = current
    onStatusChange?()
  }

  private var isClosed: Bool {
    if case .closed = stage { true } else { false }
  }

  private var canShowScreen: Bool {
    switch stage {
    case .idle, .awaitingHost, .launching, .detached, .reattaching, .running: true
    case .ended: needsScreen
    case .lost, .launchFailed, .closed: false
    }
  }

  private var isWaiting: Bool {
    switch stage {
    case .idle, .awaitingHost, .launching: surface != nil
    case .detached, .reattaching: true
    case .running: needsScreen && surface != nil
    case .lost, .ended, .launchFailed, .closed: false
    }
  }

  private var inputHandling: GhosttySurface.InputHandling {
    switch stage {
    case .idle, .awaitingHost: acceptsInput ? .hold : .discard
    case .detached, .reattaching: .hold
    case .running: needsScreen ? .hold : .pass
    case .launching, .ended: .pass
    case .lost, .launchFailed, .closed: .discard
    }
  }

  private func awaitResponse() {
    requestedAt = .now()
    updateStatusLater(after: terminals.responseLimit)
  }

  private func enter(_ next: Stage) {
    stage = next
    switch next {
    case .awaitingHost, .detached: requestedAt = nil
    case .launching, .reattaching: awaitResponse()
    default: break
    }
    updateStatus()
  }

  // 起動を頼む大きさは、makeSurface から戻った後に、画面の部品が決める。
  private func connectLater() {
    DispatchQueue.main.async { [weak self] in self?.connect() }
  }

  private func requestLaunch(_ launch: ShellLaunch) {
    guard let screen, let surface, let socket = openSocket() else { return }
    screen.setArguments(launch.arguments)
    do throws(Refusal) {
      try connection.launch(
        launch, as: id, size: surface.gridSize, settings: terminals.settings, over: socket)
      enter(.launching(launch))
    } catch {
      enter(.launchFailed(.rejected(reason: error.reason)))
    }
  }

  private func reattach() {
    guard let socket = openSocket() else { return }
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
      textRequests.forEach { connection.readText(scrollback: $0.scrollback) }
      enter(.running)
    // 終わる途中の端末ホストは、起動を ECANCELED で拒否する。同じ番号の前のシェルが終わるまでは、idInUse で拒否する。
    case (.refused(.launchFailed(errno: ECANCELED)), .launching(let launch)),
      (.refused(.idInUse), .launching(let launch)), (.disconnected, .launching(let launch)):
      _ = connection.abandonLaunch()
      enter(.awaitingHost(launch))
      terminals.retryLater { [weak self] in self?.connect() }
    case (.refused, .reattaching):
      lose()
      terminals.onLost?(false)
    case (.refused(let refusal), _): enter(.launchFailed(.rejected(reason: refusal.reason)))
    case (.disconnected, _):
      if case .running = stage { wasCut = true }
      needsScreen = true
      enter(.detached)
      terminals.retryLater { [weak self] in self?.connect() }
    case (.exited, _): end()
    case (.title(let title), _):
      if terminals.settings.title == nil { onEvent?(.title(title)) }
    case (.workingDirectory(let path), _): onEvent?(.pwd(path))
    }
  }

  private func screenRestored() {
    needsScreen = false
    updateStatus()
  }

  private func end() {
    enter(.ended)
    if surface != nil {
      leaveHostScreen()
    } else if !terminals.settings.staysOpenAfterExit {
      onEvent?(.closeRequested)
    }
  }

  private func lose() {
    stopReceiving()
    enter(.lost)
  }

  private func stopReceiving() {
    connection.close()
    screen?.stop()
    leaveHostScreen()
  }

  private func leaveHostScreen() {
    needsScreen = false
    let requests = textRequests
    textRequests = []
    requests.forEach { $0.completion(surface?.readText(scrollback: $0.scrollback) ?? "") }
  }

  private func answerTextRequest(with text: String) {
    if !textRequests.isEmpty { textRequests.removeFirst().completion(text) }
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
    if isOverdue(requestedAt, terminals.responseLimit) { return notResponding }
    guard isOverdue(unavailableSince, Self.noticeDelay) else { return .available }
    return wasCut ? .disconnected : .preparing
  }

  private var notResponding: TerminalStatus {
    .notResponding(hasRunningShells: terminals.hasRunningShells)
  }

  private func isOverdue(_ start: DispatchTime?, _ limit: DispatchTimeInterval) -> Bool {
    start.map { .now() >= $0 + limit } ?? false
  }

  private func trackWaiting() {
    if !isWaiting {
      (unavailableSince, requestedAt, wasCut) = (nil, nil, false)
    } else if unavailableSince == nil {
      unavailableSince = .now()
      updateStatusLater(after: Self.noticeDelay)
    }
  }
}

extension Refusal {
  fileprivate var reason: String {
    switch self {
    case .launchFailed(let code): String(cString: strerror(code))
    case .idInUse, .terminalNotFound, .unknown: String(cString: strerror(EPROTO))
    }
  }
}
