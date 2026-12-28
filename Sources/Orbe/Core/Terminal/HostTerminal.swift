import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

final class HostTerminal: TabTerminal {
  private enum Stage {
    case idle
    case awaitingView(TerminalLaunch)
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
  private var stage = Stage.idle
  private var screen: HostScreen?
  private var surface: GhosttySurface?
  private weak var view: SurfaceView?
  private var unavailableSince: DispatchTime?
  private var launchRequestedAt: DispatchTime?

  init(_ id: TerminalID, in terminals: HostTerminals) {
    self.id = id
    self.terminals = terminals
  }

  deinit { close() }

  var acceptsInput: Bool {
    switch stage {
    case .awaitingHost:
      switch terminals.hostState {
      case .connecting, .connected: true
      case .stopped, .launchFailed, .ended: false
      }
    case .launching, .running: true
    case .idle, .awaitingView, .disconnected, .lost, .ended, .launchFailed, .closed: false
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
    stage = .awaitingView(launch)
    view?.attachSurface()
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
    self.view = view
    guard case .awaitingView(let request) = stage else { return nil }
    let content = request.withGhosttyLaunch(in: Ghostty.shared.app) {
      (launch: ShellLaunch($0), title: $0.initialTitle)
    }
    guard let (launch, title) = content else {
      enter(.launchFailed(.unreadableInput))
      return nil
    }
    let settings = terminals.settings
    let connection = HostTerminalConnection()
    let screen = HostScreen(
      connection, arguments: launch.arguments, staysOpenAfterExit: settings.staysOpenAfterExit)
    guard let surface = GhosttySurface(screen, in: view) else { return nil }
    connection.onEvent = { [weak self] in self?.receive($0) }
    surface.onEvent = { [weak self] in self?.onEvent?($0) }
    screen.start(surface)
    self.screen = screen
    self.surface = surface
    if let title = settings.title ?? title { reportLater(.title(title)) }
    unavailableSince = .now()
    updateStatusLater(after: Self.noticeDelay)
    enter(.awaitingHost(launch))
    // 起動を頼む大きさは、この呼び出しから戻った後に、画面の部品が決める。
    DispatchQueue.main.async { [weak self] in self?.requestLaunch() }
    return surface
  }

  func recover() { terminals.recover(from: status) }

  func close() {
    guard !isClosed else { return }
    terminals.remove(self)
    if let screen {
      switch stage {
      case .launching, .running: terminals.stopShell(over: screen.connection)
      case .disconnected:
        terminals.stopShell(id)
        screen.connection.close()
      default: screen.connection.close()
      }
      screen.stop()
    }
    stage = .closed
    screen = nil
    surface = nil
  }

  func requestLaunch() {
    guard case .awaitingHost(let launch) = stage, let screen, let surface,
      let socket = terminals.openSocket(orRetry: { [weak self] in self?.requestLaunch() })
    else { return }
    do throws(Refusal) {
      try screen.connection.launch(
        launch, as: id, size: surface.gridSize, settings: terminals.settings, over: socket)
      launchRequestedAt = .now()
      updateStatusLater(after: terminals.responseLimit)
      enter(.launching(launch))
    } catch {
      enter(.launchFailed(.rejected(reason: error.reason)))
    }
  }

  func loseHost() -> Bool {
    switch stage {
    case .launching(let launch) where screen?.connection.abandonLaunch() == true:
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
    guard screen != nil else { return }
    stopReceiving()
    enter(.ended)
  }

  func apply(_ settings: HostTerminalSettings, insteadOf previous: HostTerminalSettings) {
    guard let screen else { return }
    screen.connection.apply(settings.whileRunning)
    if let title = settings.title, title != previous.title { reportLater(.title(title)) }
  }

  func updateStatus() {
    screen?.setAcceptsInput(acceptsInput)
    let current = currentStatus
    guard current != status else { return }
    status = current
    onStatusChange?()
  }

  private var isClosed: Bool {
    if case .closed = stage { true } else { false }
  }

  private var currentStatus: TerminalStatus {
    switch stage {
    case .idle, .awaitingView, .running, .ended, .closed: .available
    case .awaitingHost, .launching: statusBeforeRunning
    case .disconnected: isNoticeDue ? .disconnected : .available
    case .lost: .lost
    case .launchFailed(let failure): .launchFailed(failure)
    }
  }

  private var statusBeforeRunning: TerminalStatus {
    switch terminals.hostState {
    case .connecting(isUnresponsive: true): notResponding
    case .connecting, .connected:
      isResponseOverdue ? notResponding : isNoticeDue ? .preparing : .available
    case .stopped: .hostStopped
    case .launchFailed(let failure): .hostLaunchFailed(failure)
    case .ended: .available
    }
  }

  private var notResponding: TerminalStatus {
    .notResponding(hasRunningShells: terminals.hasRunningShells)
  }

  private var isNoticeDue: Bool {
    unavailableSince.map { .now() >= $0 + Self.noticeDelay } ?? false
  }

  private var isResponseOverdue: Bool {
    launchRequestedAt.map { .now() >= $0 + terminals.responseLimit } ?? false
  }

  private func enter(_ next: Stage) {
    stage = next
    switch next {
    case .awaitingHost: launchRequestedAt = nil
    case .running: (unavailableSince, launchRequestedAt) = (nil, nil)
    case .disconnected:
      unavailableSince = .now()
      updateStatusLater(after: Self.noticeDelay)
    default: break
    }
    updateStatus()
  }

  private func receive(_ event: HostTerminalConnection.Event) {
    switch (event, stage) {
    case (.attached, _): enter(.running)
    // 終わる途中の端末ホストは、起動を ECANCELED で拒否する。
    case (.refused(.launchFailed(errno: ECANCELED)), .launching(let launch)),
      (.disconnected, .launching(let launch)):
      _ = screen?.connection.abandonLaunch()
      enter(.awaitingHost(launch))
      terminals.retryLater { [weak self] in self?.requestLaunch() }
    case (.refused(let refusal), _): enter(.launchFailed(.rejected(reason: refusal.reason)))
    case (.disconnected, _): enter(.disconnected)
    case (.exited, _): enter(.ended)
    case (.title(let title), _):
      if terminals.settings.title == nil { onEvent?(.title(title)) }
    case (.workingDirectory(let path), _): onEvent?(.pwd(path))
    }
  }

  private func stopReceiving() {
    screen?.connection.close()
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

extension Refusal {
  fileprivate var reason: String {
    switch self {
    case .launchFailed(let code): String(cString: strerror(code))
    case .idInUse, .terminalNotFound, .unknown: String(cString: strerror(EPROTO))
    }
  }
}
