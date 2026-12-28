import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

final class HostTerminal: TabTerminal {
  private enum Stage {
    case idle
    case awaitingHost(ShellLaunch)
    case launching(ShellLaunch)
    case running
    case disconnected
    case lost
    case ended
    case launchFailed(TerminalStatus.LaunchFailure)
    case closed
  }

  private static let noticeDelay = DispatchTimeInterval.seconds(1)

  var onEvent: ((TerminalEvent) -> Void)?
  var onStatusChange: (() -> Void)?
  private(set) var status = TerminalStatus.available

  private let id: TerminalID
  private let terminals: HostTerminals
  private let connection = HostTerminalConnection()
  private var stage = Stage.idle
  private var screen: HostScreen?
  private var surface: GhosttySurface?
  private var unavailableSince: DispatchTime?
  private var requestedAt: DispatchTime?

  init(_ id: TerminalID, in terminals: HostTerminals) {
    self.id = id
    self.terminals = terminals
    connection.onEvent = { [weak self] in self?.receive($0) }
  }

  deinit { close() }

  var acceptsInput: Bool {
    switch stage {
    case .idle, .awaitingHost: surface != nil && terminals.canReachHost
    case .launching, .running: true
    case .disconnected, .lost, .ended, .launchFailed, .closed: false
    }
  }

  var hasRunningShell: Bool {
    switch stage {
    case .running, .disconnected: true
    default: false
    }
  }

  var needsConfirmQuit: Bool { hasRunningShell && surface?.needsConfirmQuit == true }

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

  func reconnect(to terminal: RunningTerminal) {}

  func keep(_ value: Data) {}

  func paste(_ text: String) {
    if acceptsInput { surface?.paste(text) }
  }

  func press(_ key: SurfaceKeyInput) {
    if acceptsInput { surface?.press(key) }
  }

  func readText(scrollback: Bool, completion: @escaping (String) -> Void) {
    completion(surface?.readText(scrollback: scrollback) ?? "")
  }

  func makeSurface(in view: SurfaceView) -> GhosttySurface? {
    guard surface == nil, canShowScreen else { return nil }
    let screen = HostScreen(
      connection, arguments: [], staysOpenAfterExit: terminals.settings.staysOpenAfterExit)
    guard let surface = GhosttySurface(screen, in: view) else { return nil }
    surface.onEvent = { [weak self] in self?.onEvent?($0) }
    screen.start(surface)
    self.screen = screen
    self.surface = surface
    updateStatus()
    connectLater()
    return surface
  }

  func recover() { terminals.recover(from: status) }

  func close() {
    guard !isClosed else { return }
    terminals.remove(self)
    switch stage {
    case .launching, .running: terminals.stopShell(over: connection)
    case .disconnected:
      terminals.stopShell(id)
      connection.close()
    default: connection.close()
    }
    screen?.stop()
    stage = .closed
    screen = nil
    surface = nil
  }

  func connect() {
    if case .awaitingHost(let launch) = stage { requestLaunch(launch) }
  }

  func loseHost() -> Bool {
    switch stage {
    case .launching(let launch) where connection.abandonLaunch():
      enter(.awaitingHost(launch))
      return false
    case .launching, .running, .disconnected:
      stopReceiving()
      enter(.lost)
      return true
    default: return false
    }
  }

  func freeze() {
    stopReceiving()
    enter(.ended)
  }

  func apply(_ settings: HostTerminalSettings, insteadOf previous: HostTerminalSettings) {
    switch stage {
    case .idle, .closed: return
    case .launching, .running: connection.apply(settings.whileRunning)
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
    case .idle, .awaitingHost, .launching, .running, .disconnected: true
    case .lost, .ended, .launchFailed, .closed: false
    }
  }

  private var isWaiting: Bool {
    switch stage {
    case .idle, .awaitingHost, .launching: surface != nil
    case .disconnected: true
    case .running, .lost, .ended, .launchFailed, .closed: false
    }
  }

  private var inputHandling: GhosttySurface.InputHandling {
    switch stage {
    case .idle, .awaitingHost: acceptsInput ? .hold : .discard
    case .launching, .running, .disconnected, .ended: .pass
    case .lost, .launchFailed, .closed: .discard
    }
  }

  private func enter(_ next: Stage) {
    stage = next
    switch next {
    case .awaitingHost: requestedAt = nil
    case .launching:
      requestedAt = .now()
      updateStatusLater(after: terminals.responseLimit)
    default: break
    }
    updateStatus()
  }

  // 起動を頼む大きさは、makeSurface から戻った後に、画面の部品が決める。
  private func connectLater() {
    DispatchQueue.main.async { [weak self] in self?.connect() }
  }

  private func requestLaunch(_ launch: ShellLaunch) {
    guard let screen, let surface,
      let socket = terminals.openSocket(orRetry: { [weak self] in self?.connect() })
    else { return }
    screen.setArguments(launch.arguments)
    do throws(Refusal) {
      try connection.launch(
        launch, as: id, size: surface.gridSize, settings: terminals.settings, over: socket)
      enter(.launching(launch))
    } catch {
      enter(.launchFailed(.rejected(reason: error.reason)))
    }
  }

  private func receive(_ event: HostTerminalConnection.Event) {
    switch (event, stage) {
    case (.attached, _): enter(.running)
    // 終わる途中の端末ホストは、起動を ECANCELED で拒否する。
    case (.refused(.launchFailed(errno: ECANCELED)), .launching(let launch)),
      (.disconnected, .launching(let launch)):
      _ = connection.abandonLaunch()
      enter(.awaitingHost(launch))
      terminals.retryLater { [weak self] in self?.connect() }
    case (.refused(let refusal), _): enter(.launchFailed(.rejected(reason: refusal.reason)))
    case (.disconnected, _): enter(.disconnected)
    case (.exited, _): enter(.ended)
    case (.title(let title), _):
      if terminals.settings.title == nil { onEvent?(.title(title)) }
    case (.workingDirectory(let path), _): onEvent?(.pwd(path))
    }
  }

  private func stopReceiving() {
    connection.close()
    screen?.stop()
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
    case .disconnected: isOverdue(unavailableSince, Self.noticeDelay) ? .disconnected : .available
    case .running, .ended, .closed: .available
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
    return isOverdue(unavailableSince, Self.noticeDelay) ? .preparing : .available
  }

  private var notResponding: TerminalStatus {
    .notResponding(hasRunningShells: terminals.hasRunningShells)
  }

  private func isOverdue(_ start: DispatchTime?, _ limit: DispatchTimeInterval) -> Bool {
    start.map { .now() >= $0 + limit } ?? false
  }

  private func trackWaiting() {
    if !isWaiting {
      (unavailableSince, requestedAt) = (nil, nil)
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
