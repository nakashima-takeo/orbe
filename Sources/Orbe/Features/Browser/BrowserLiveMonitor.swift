import Foundation

/// ウィンドウ可視性に応じた LIVE 監視間隔の区分。
enum BrowserLiveVisibility: Equatable, Sendable {
  case foreground
  case backgroundVisible
  case hidden

  func pollingInterval(config: BrowserLiveEngine.Config) -> TimeInterval? {
    switch self {
    case .foreground: config.foregroundInterval
    case .backgroundVisible: config.backgroundVisibleInterval
    case .hidden: nil
    }
  }
}

/// バックグラウンドでのローカル開発サーバー監視窓口。
@MainActor
protocol BrowserLiveMonitoring: AnyObject {
  var onSnapshot: ((BrowserLiveObservedSnapshot) -> Void)? { get set }
  func start()
  func stop()
  func updateWatchedRoots(_ roots: Set<String>)
  func updateVisibility(_ visibility: BrowserLiveVisibility)
}

/// テスト隔離用の無害な監視器。OS 走査・ソケット接続・タイマー予約を一切行わない。
@MainActor
final class NoopBrowserLiveMonitor: BrowserLiveMonitoring {
  var onSnapshot: ((BrowserLiveObservedSnapshot) -> Void)?
  func start() {}
  func stop() {}
  func updateWatchedRoots(_ roots: Set<String>) {}
  func updateVisibility(_ visibility: BrowserLiveVisibility) {}
}

/// 本番監視器とテスト隔離フェイクを切り替える生成入口。
@MainActor
enum BrowserLiveMonitorFactory {
  nonisolated(unsafe) static var makeOverride: (@MainActor () -> BrowserLiveMonitoring)?

  static func make() -> BrowserLiveMonitoring {
    makeOverride?() ?? SystemBrowserLiveMonitor()
  }
}

/// 単一 `TimerClock` と専用直列キューで `BrowserLiveEngine` を駆動する本番監視器。
@MainActor
final class SystemBrowserLiveMonitor: BrowserLiveMonitoring {
  var onSnapshot: ((BrowserLiveObservedSnapshot) -> Void)?

  private let scanner: BrowserLiveProcessScanning
  private let prober: BrowserLiveHTTPProbing
  private var engine: BrowserLiveEngine
  private let clock: TimerClock
  private let scanQueue: DispatchQueue

  private(set) var isStarted = false
  private(set) var watchedRoots: Set<String> = []
  private(set) var visibility: BrowserLiveVisibility = .foreground
  private var generation: UInt64 = 0
  private var timerToken: UInt64 = 0
  private var isScanning = false
  private var needsRescan = false
  nonisolated(unsafe) private var cancelTimer: (@Sendable () -> Void)?

  init(
    scanner: BrowserLiveProcessScanning = SystemBrowserLiveProcessScanner(),
    prober: BrowserLiveHTTPProbing = LoopbackBrowserLiveHTTPProber(),
    engine: BrowserLiveEngine = BrowserLiveEngine(),
    clock: TimerClock = .uptime,
    scanQueue: DispatchQueue = DispatchQueue(label: "orbe.browser.live.scan", qos: .utility)
  ) {
    self.scanner = scanner
    self.prober = prober
    self.engine = engine
    self.clock = clock
    self.scanQueue = scanQueue
  }

  deinit {
    cancelTimer?()
  }

  func start() {
    guard !isStarted else { return }
    isStarted = true
    generation &+= 1
    if visibility != .hidden && shouldObserve {
      requestScan()
    } else {
      rescheduleTimer()
    }
  }

  func stop() {
    guard isStarted else { return }
    isStarted = false
    generation &+= 1
    isScanning = false
    needsRescan = false
    disarmTimer()
    engine.cancelInFlightProbes()
  }

  func updateWatchedRoots(_ roots: Set<String>) {
    guard roots != watchedRoots else { return }
    watchedRoots = roots
    let didSnapshotChange = engine.updateWatchedRoots(roots)
    if isStarted, didSnapshotChange {
      onSnapshot?(engine.snapshot)
    }
    guard isStarted, visibility != .hidden else { return }
    guard shouldObserve else {
      needsRescan = false
      disarmTimer()
      return
    }
    requestScan()
  }

  func updateVisibility(_ next: BrowserLiveVisibility) {
    guard next != visibility else { return }
    let wasHidden = visibility == .hidden
    visibility = next
    guard isStarted else { return }
    if next == .hidden {
      needsRescan = false
      disarmTimer()
      return
    }
    if wasHidden {
      if shouldObserve {
        requestScan()
      }
    } else {
      rescheduleTimer()
    }
  }

  private var shouldObserve: Bool {
    !watchedRoots.isEmpty
  }

  private func requestScan() {
    guard isStarted, visibility != .hidden else { return }
    if isScanning {
      needsRescan = true
      return
    }
    disarmTimer()
    isScanning = true
    needsRescan = false
    let currentGeneration = generation
    let roots = watchedRoots
    let preferredPIDs = engine.preferredPIDsByKey
    let scanner = self.scanner
    scanQueue.async { [weak self] in
      let sockets = scanner.scan(watchedRoots: roots, preferredPIDsByKey: preferredPIDs)
      DispatchQueue.main.async {
        self?.handleScanCompleted(sockets, scannedRoots: roots, generation: currentGeneration)
      }
    }
  }

  private func handleScanCompleted(
    _ sockets: [BrowserLiveListeningSocket],
    scannedRoots: Set<String>,
    generation completedGeneration: UInt64
  ) {
    guard isStarted, generation == completedGeneration else { return }
    let allowProbes = visibility != .hidden
    let update = engine.ingestScan(
      sockets, scannedRoots: scannedRoots, now: clock.now(), allowProbes: allowProbes)
    if update.didSnapshotChange {
      onSnapshot?(update.snapshot)
    }
    guard allowProbes, !update.probesToRun.isEmpty else {
      finishScanCycle()
      return
    }
    let probes = update.probesToRun
    let prober = self.prober
    scanQueue.async { [weak self] in
      let outcomes = probes.map { request in
        BrowserLiveEngine.ProbeOutcome(
          key: request.key,
          identity: request.identity,
          result: prober.probe(
            addresses: request.addresses,
            displayHost: request.displayHost,
            port: request.key.port))
      }
      DispatchQueue.main.async {
        self?.handleProbesCompleted(outcomes, generation: completedGeneration)
      }
    }
  }

  private func handleProbesCompleted(
    _ outcomes: [BrowserLiveEngine.ProbeOutcome],
    generation completedGeneration: UInt64
  ) {
    guard isStarted, generation == completedGeneration else { return }
    let applied = engine.applyProbeOutcomes(outcomes, now: clock.now())
    if applied.didSnapshotChange {
      onSnapshot?(applied.snapshot)
    }
    finishScanCycle()
  }

  private func finishScanCycle() {
    isScanning = false
    guard isStarted, visibility != .hidden, shouldObserve else {
      needsRescan = false
      disarmTimer()
      return
    }
    if needsRescan {
      needsRescan = false
      requestScan()
      return
    }
    rescheduleTimer()
  }

  private func rescheduleTimer() {
    disarmTimer()
    guard isStarted, !isScanning, visibility != .hidden, shouldObserve else { return }
    let now = clock.now()
    guard let deadline = engine.nextDeadline(now: now, visibility: visibility) else { return }
    if deadline <= now {
      requestScan()
      return
    }
    timerToken &+= 1
    let currentGeneration = generation
    let currentToken = timerToken
    // `ManualClock` が `queue.sync` で発火するため、main ではなく `scanQueue` で受けて main へ戻す。
    cancelTimer = clock.schedule(deadline, scanQueue) { [weak self] in
      DispatchQueue.main.async {
        self?.handleTimerFired(generation: currentGeneration, token: currentToken)
      }
    }
  }

  private func handleTimerFired(generation firedGeneration: UInt64, token firedToken: UInt64) {
    guard isStarted, generation == firedGeneration, timerToken == firedToken else { return }
    cancelTimer = nil
    guard visibility != .hidden, shouldObserve else { return }
    requestScan()
  }

  private func disarmTimer() {
    timerToken &+= 1
    cancelTimer?()
    cancelTimer = nil
  }
}
