import Foundation
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire

final class HostTerminals: TabTerminals {
  enum HostState: Equatable {
    case connecting(isUnresponsive: Bool)
    case connected
    case stopped
    case launchFailed(TerminalStatus.HostLaunchFailure)
    case ended
  }

  private struct WeakTerminal {
    weak var terminal: HostTerminal?
  }

  private static let retryInterval = DispatchTimeInterval.milliseconds(100)

  var onListed: ((_ running: [RunningTerminal], _ isRemainingHost: Bool) -> Void)?
  var onUnavailable: (() -> Void)?
  var onLost: ((_ showsNotice: Bool) -> Void)?
  let responseLimit: DispatchTimeInterval
  private(set) var settings = Ghostty.shared.hostSettings
  var sizeInWindow: TerminalSize?
  private(set) var hostState: HostState {
    didSet { if hostState != oldValue { terminals.forEach { $0.updateStatus() } } }
  }

  private let paths: TerminalHostPaths
  private let link: TerminalHostLink
  private let repeatLimit: Duration
  private var attempt = 0
  private var reopenedAt: SuspendingClock.Instant?
  private var members: [WeakTerminal] = []
  private var stopping: [HostTerminalConnection] = []
  private var settingsObserver: (any NSObjectProtocol)?
  private var onCaughtUp: (() -> Void)?

  init(
    _ paths: TerminalHostPaths, link: TerminalHostLink,
    hostState: HostState = .connecting(isUnresponsive: false),
    responseLimit: DispatchTimeInterval = .seconds(10), repeatLimit: Duration = .seconds(60)
  ) {
    self.paths = paths
    self.link = link
    self.hostState = hostState
    self.responseLimit = responseLimit
    self.repeatLimit = repeatLimit
    settingsObserver = NotificationCenter.default.addObserver(
      forName: Ghostty.hostSettingsDidChange, object: nil, queue: nil
    ) { [weak self] _ in self?.applySettings() }
    MainActor.assumeIsolated {
      link.onLost = { [weak self] in self?.hostEnded($0) }
      link.onUnresponsiveChange = { [weak self] in self?.hostResponsivenessChanged($0) }
    }
  }

  deinit { settingsObserver.map(NotificationCenter.default.removeObserver) }

  var isListing: Bool {
    if case .connecting = hostState { true } else { false }
  }

  var canStartTerminals: Bool { hostState == .connected }

  // セルの大きさの 0 は、不明を表す。
  var sizeWithoutScreen: TerminalSize {
    sizeInWindow ?? TerminalSize(columns: 80, rows: 24, cellWidth: 0, cellHeight: 0)
  }

  var needsConfirmQuit: Bool {
    (awaitsRemainingHost && settings.closeConfirmation != .never)
      || terminals.contains(where: \.needsConfirmQuit)
  }
  var hasRunningShells: Bool {
    awaitsRemainingHost || terminals.contains(where: \.hasRunningShell)
  }
  var terminals: [HostTerminal] { members.compactMap(\.terminal) }

  var canReachHost: Bool {
    switch hostState {
    case .connecting, .connected: true
    case .stopped, .launchFailed, .ended: false
    }
  }

  // 前から動いている端末ホストの一覧が届くまでは、動いているシェルがあるか分からない。
  private var awaitsRemainingHost: Bool {
    isListing && MainActor.assumeIsolated { link.mayReachRemainingHost }
  }

  func start() { reachHost(isReopening: false, stoppingCurrent: false) }

  func makeTerminal(for tabId: Int) -> any TabTerminal {
    let terminal = HostTerminal(TerminalID(tabId), in: self)
    members.append(WeakTerminal(terminal: terminal))
    return terminal
  }

  func remove(_ terminal: HostTerminal) {
    members.removeAll { $0.terminal == nil || $0.terminal === terminal }
    checkCaughtUp()
  }

  func whenCaughtUp(_ body: @escaping () -> Void) {
    guard terminals.contains(where: \.isCatchingUp) else { return body() }
    onCaughtUp = body
    // 端末ごとに計ると、接続が切れるたびに計り直すので、切れ続ける端末があると終わらない。
    DispatchQueue.main.asyncAfter(deadline: .now() + responseLimit) { [weak self] in
      self?.finishCatchingUp()
    }
  }

  func checkCaughtUp() {
    guard onCaughtUp != nil else { return }
    // 端末の段階を変える処理の途中で呼ばれるので、その処理が済んでから確かめる。
    DispatchQueue.main.async { [weak self] in
      guard let self, !terminals.contains(where: \.isCatchingUp) else { return }
      finishCatchingUp()
    }
  }

  private func finishCatchingUp() {
    let body = onCaughtUp
    onCaughtUp = nil
    body?()
  }

  func recover(from status: TerminalStatus) {
    switch status {
    case .notResponding:
      reachHost(isReopening: true, stoppingCurrent: true)
      loseShells(showsNotice: false)
    case .hostStopped: reachHost(isReopening: true, stoppingCurrent: false)
    case .hostLaunchFailed: reachHost(isReopening: false, stoppingCurrent: false)
    case .available, .preparing, .launchFailed, .disconnected, .lost: break
    }
  }

  @MainActor func stopAll() async {
    attempt += 1
    hostState = .ended
    terminals.forEach { $0.freeze() }
    await link.stopHost()
  }

  @MainActor func leaveAll() async {
    link.leave()
    attempt += 1
    hostState = .ended
    let leaving = DispatchGroup()
    for terminal in terminals {
      leaving.enter()
      terminal.leave { leaving.leave() }
    }
    for connection in stopping {
      leaving.enter()
      connection.closeAfterSending { leaving.leave() }
    }
    await withCheckedContinuation { left in leaving.notify(queue: .main) { left.resume() } }
  }

  func openSocket(orRetry retry: @escaping () -> Void) -> Int32? {
    guard hostState == .connected else { return nil }
    if let socket = try? UnixSocket.connect(to: paths.socket) { return socket }
    retryLater(retry)
    return nil
  }

  func retryLater(_ retry: @escaping () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryInterval, execute: retry)
  }

  // 画面を求めた接続には、シェルが終わるまで出力が届き続けるので、画面の無い接続に引き継ぐ。
  // 引き継ぐ前に Orbe が終わっても停止が届くよう、元の接続でも止める。
  func stopShell(_ id: TerminalID, takingOver connection: HostTerminalConnection) {
    stop(over: connection) {}
    stopShell(id)
  }

  func stopShell(_ id: TerminalID, over connection: HostTerminalConnection) {
    stop(over: connection) { [weak self] in
      self?.retryLater { [weak self] in self?.stopShell(id) }
    }
  }

  func stopShell(_ id: TerminalID) {
    guard let socket = openSocket(orRetry: { [weak self] in self?.stopShell(id) }) else { return }
    let connection = HostTerminalConnection()
    connection.open(id, settings: settings.whileRunning, isVisible: false, over: socket)
    stopShell(id, over: connection)
  }

  // すぐに閉じると、ソケットが詰まっているときに停止が届かないので、終了か切断が届くまで接続を保つ。
  private func stop(
    over connection: HostTerminalConnection, onDisconnect: @escaping () -> Void
  ) {
    stopping.append(connection)
    connection.onEvent = { [weak self, weak connection] event in
      guard let self, event.isLast else { return }
      stopping.removeAll { $0 === connection }
      if event == .disconnected { onDisconnect() }
    }
    connection.stop()
  }

  private func reachHost(isReopening: Bool, stoppingCurrent: Bool) {
    attempt += 1
    let attempt = attempt
    hostState = .connecting(isUnresponsive: false)
    Task { @MainActor [weak self, link] in
      guard self?.attempt == attempt else { return }
      if stoppingCurrent {
        await link.stopHost()
        guard self?.attempt == attempt else { return }
      }
      let result: Result<[RunningTerminal], any Error>
      do {
        result = .success(try await link.connect())
      } catch {
        result = .failure(error)
      }
      guard let self, self.attempt == attempt else { return }
      switch result {
      case .success(let running):
        if isReopening { reopenedAt = SuspendingClock.now }
        hostState = .connected
        onListed?(running, link.mayReachRemainingHost)
        terminals.forEach { $0.connect() }
      case .failure(let failure as TerminalHostLink.ConnectFailure):
        hostState = .launchFailed(reason(of: failure))
        loseShells(showsNotice: false)
        onUnavailable?()
      case .failure: break
      }
    }
  }

  private func reason(
    of failure: TerminalHostLink.ConnectFailure
  ) -> TerminalStatus.HostLaunchFailure {
    switch failure {
    case .notBundled: .notBundled
    case .launchRejected(let reason): .rejected(reason: reason)
    case .exitedAtLaunch: .endsAtLaunch(stateDirectory: paths.stateDirectory)
    }
  }

  private func hostResponsivenessChanged(_ isUnresponsive: Bool) {
    if case .connecting = hostState { hostState = .connecting(isUnresponsive: isUnresponsive) }
  }

  private func hostEnded(_ end: TerminalHostLink.HostEnd) {
    guard hostState != .ended else { return }
    let hasCrashedAgain =
      end == .crashed && reopenedAt.map { SuspendingClock.now - $0 < repeatLimit } ?? false
    if hasCrashedAgain {
      attempt += 1
      hostState = .stopped
    } else {
      reachHost(isReopening: end == .crashed, stoppingCurrent: false)
    }
    loseShells(showsNotice: !hasCrashedAgain)
  }

  private func loseShells(showsNotice: Bool) {
    let lost = terminals.filter { $0.loseHost() }
    if !lost.isEmpty { onLost?(showsNotice) }
  }

  private func applySettings() {
    let previous = settings
    settings = Ghostty.shared.hostSettings
    terminals.forEach { $0.apply(settings, insteadOf: previous) }
  }
}
