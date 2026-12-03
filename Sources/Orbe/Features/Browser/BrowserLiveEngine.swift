import Darwin
import Foundation

/// workspace 非依存の OS 観測状態機械。
/// 出現／消失デバウンス・`(identity, port)` 判定キャッシュ・初回スキャン個体属性 `isBaseline`・
/// `.retryable` 指数バックオフ再試行・単一タイマー用の最早期限計算を担う。
struct BrowserLiveEngine: Sendable {
  private struct ProbeCacheKey: Hashable, Sendable {
    let identity: BrowserLiveProcessIdentity
    let port: UInt16
  }

  private enum CachedProbe: Equatable, Sendable {
    case html
    case nonHTML
    case retryable(attempts: Int, nextRetryAt: TimerClock.Instant)
  }

  private enum TrackPhase: Equatable, Sendable {
    case pendingAppear(
      identity: BrowserLiveProcessIdentity,
      addresses: [BrowserLiveProbeAddress],
      since: TimerClock.Instant)
    case probing(
      identity: BrowserLiveProcessIdentity,
      addresses: [BrowserLiveProbeAddress],
      since: TimerClock.Instant)
    case running(identity: BrowserLiveProcessIdentity, url: URL)
    case pendingDisappear(
      identity: BrowserLiveProcessIdentity,
      url: URL,
      since: TimerClock.Instant)
  }

  private struct ObservedTrack: Equatable, Sendable {
    /// 初回スキャンで生成された個体のみ `true`。非 HTML 確定・消滅でトラックごと破棄される。
    let isBaseline: Bool
    var phase: TrackPhase
  }

  private struct ScanContext {
    let isFirstScan: Bool
    let now: TimerClock.Instant
    let allowProbes: Bool
  }

  let config: Config
  private var tracks: [BrowserLiveObservedKey: ObservedTrack] = [:]
  private var probeCache: [ProbeCacheKey: CachedProbe] = [:]
  private(set) var hasCompletedBaseline = false
  private var lastScanAt: TimerClock.Instant?
  private(set) var snapshot: BrowserLiveObservedSnapshot = .empty

  init(config: Config = .default) {
    self.config = config
  }

  var cachedProbeCount: Int { probeCache.count }

  /// 稼働中（消失デバウンス中を含む）トラックの代表 PID 対応表。
  var preferredPIDsByKey: [BrowserLiveObservedKey: pid_t] {
    var result: [BrowserLiveObservedKey: pid_t] = [:]
    for (key, track) in tracks {
      switch track.phase {
      case .running(let identity, _), .pendingDisappear(let identity, _, _):
        result[key] = identity.pid
      case .pendingAppear, .probing:
        break
      }
    }
    return result
  }

  mutating func ingestScan(
    _ sockets: [BrowserLiveListeningSocket],
    now: TimerClock.Instant,
    allowProbes: Bool = true
  ) -> ScanUpdate {
    lastScanAt = now
    let context = ScanContext(
      isFirstScan: !hasCompletedBaseline, now: now, allowProbes: allowProbes)
    hasCompletedBaseline = true

    var socketsByKey: [BrowserLiveObservedKey: BrowserLiveListeningSocket] = [:]
    var aliveCacheKeys: Set<ProbeCacheKey> = []
    for socket in sockets {
      socketsByKey[socket.observedKey] = socket
      aliveCacheKeys.insert(ProbeCacheKey(identity: socket.identity, port: socket.port))
    }
    probeCache = probeCache.filter { aliveCacheKeys.contains($0.key) }

    expireMissingTracks(presentKeys: Set(socketsByKey.keys), now: now)

    var probesToRun: [ProbeRequest] = []
    for key in socketsByKey.keys.sorted() {
      guard let socket = socketsByKey[key] else { continue }
      reconcileObservedSocket(socket, key: key, context: context, probesToRun: &probesToRun)
    }

    let didChange = refreshSnapshot()
    return ScanUpdate(
      probesToRun: probesToRun, snapshot: snapshot, didSnapshotChange: didChange)
  }

  mutating func applyProbeOutcomes(
    _ outcomes: [ProbeOutcome],
    now: TimerClock.Instant
  ) -> ProbeApplyResult {
    for outcome in outcomes {
      guard let track = tracks[outcome.key],
        case .probing(let identity, let addresses, let since) = track.phase,
        identity == outcome.identity
      else { continue }
      let cacheKey = ProbeCacheKey(identity: outcome.identity, port: outcome.key.port)
      switch outcome.result {
      case .html:
        probeCache[cacheKey] = .html
        if let url = BrowserLivePortFilter.serverURL(
          displayHost: outcome.key.displayHost, port: outcome.key.port)
        {
          tracks[outcome.key]?.phase = .running(identity: outcome.identity, url: url)
        } else {
          tracks.removeValue(forKey: outcome.key)
        }
      case .nonHTML:
        probeCache[cacheKey] = .nonHTML
        tracks.removeValue(forKey: outcome.key)
      case .retryable:
        recordRetryable(
          key: outcome.key,
          cacheKey: cacheKey,
          pending: PendingState(identity: identity, addresses: addresses, since: since),
          now: now)
      }
    }
    let didChange = refreshSnapshot()
    return ProbeApplyResult(snapshot: snapshot, didSnapshotChange: didChange)
  }

  /// 単一 `TimerClock` で駆動するための最早発火時刻を返す（不可視時は `nil`）。
  func nextDeadline(
    now: TimerClock.Instant,
    visibility: BrowserLiveVisibility
  ) -> TimerClock.Instant? {
    guard let interval = visibility.pollingInterval(config: config) else { return nil }
    guard let lastScanAt else { return now }
    var earliest = lastScanAt + interval

    for (key, track) in tracks {
      switch track.phase {
      case .pendingAppear(let identity, _, let since):
        let appearAt = since + config.appearDebounce
        let cacheKey = ProbeCacheKey(identity: identity, port: key.port)
        let candidate: TimerClock.Instant
        if case .retryable(_, let retryAt) = probeCache[cacheKey] {
          candidate = max(appearAt, retryAt)
        } else {
          candidate = appearAt
        }
        if candidate > now {
          earliest = min(earliest, candidate)
        }
      case .pendingDisappear(_, _, let since):
        let disappearAt = since + config.disappearDebounce
        if disappearAt > now {
          earliest = min(earliest, disappearAt)
        }
      case .probing, .running:
        break
      }
    }
    return earliest
  }

  private struct PendingState {
    let identity: BrowserLiveProcessIdentity
    let addresses: [BrowserLiveProbeAddress]
    let since: TimerClock.Instant
  }

  private mutating func recordRetryable(
    key: BrowserLiveObservedKey,
    cacheKey: ProbeCacheKey,
    pending: PendingState,
    now: TimerClock.Instant
  ) {
    let previousAttempts: Int
    if case .retryable(let attempts, _) = probeCache[cacheKey] {
      previousAttempts = attempts
    } else {
      previousAttempts = 0
    }
    if previousAttempts < config.retryDelays.count {
      let delay = config.retryDelays[previousAttempts]
      probeCache[cacheKey] = .retryable(attempts: previousAttempts + 1, nextRetryAt: now + delay)
      tracks[key]?.phase = .pendingAppear(
        identity: pending.identity, addresses: pending.addresses, since: pending.since)
    } else {
      probeCache[cacheKey] = .nonHTML
      tracks.removeValue(forKey: key)
    }
  }

  private mutating func expireMissingTracks(
    presentKeys: Set<BrowserLiveObservedKey>,
    now: TimerClock.Instant
  ) {
    for key in tracks.keys where !presentKeys.contains(key) {
      guard let track = tracks[key] else { continue }
      switch track.phase {
      case .pendingAppear, .probing:
        tracks.removeValue(forKey: key)
      case .running(let identity, let url):
        tracks[key]?.phase = .pendingDisappear(identity: identity, url: url, since: now)
      case .pendingDisappear(_, _, let since):
        if now - since >= config.disappearDebounce {
          tracks.removeValue(forKey: key)
        }
      }
    }
  }

  private mutating func reconcileObservedSocket(
    _ socket: BrowserLiveListeningSocket,
    key: BrowserLiveObservedKey,
    context: ScanContext,
    probesToRun: inout [ProbeRequest]
  ) {
    let cached = probeCache[ProbeCacheKey(identity: socket.identity, port: socket.port)]
    guard cached != .nonHTML else {
      tracks.removeValue(forKey: key)
      return
    }
    guard updateTrack(socket, key: key, cached: cached, context: context) else { return }
    evaluateAppearDebounce(key: key, cached: cached, context: context, probesToRun: &probesToRun)
  }

  /// 観測されたソケットをトラックへ反映し、出現デバウンス評価を続行すべきなら `true` を返す。
  private mutating func updateTrack(
    _ socket: BrowserLiveListeningSocket,
    key: BrowserLiveObservedKey,
    cached: CachedProbe?,
    context: ScanContext
  ) -> Bool {
    guard let existing = tracks[key] else {
      tracks[key] = ObservedTrack(
        isBaseline: context.isFirstScan,
        phase: .pendingAppear(
          identity: socket.identity, addresses: socket.probeAddresses, since: context.now))
      return true
    }
    switch existing.phase {
    case .pendingAppear(let oldId, _, let since):
      if oldId == socket.identity {
        tracks[key]?.phase = .pendingAppear(
          identity: socket.identity, addresses: socket.probeAddresses, since: since)
      } else {
        resetTrack(socket, key: key, now: context.now)
      }
      return true
    case .probing(let oldId, _, _):
      guard oldId != socket.identity else { return false }
      resetTrack(socket, key: key, now: context.now)
      return true
    case .running(let oldId, let url):
      guard oldId != socket.identity else { return false }
      replaceRunningTrack(socket, key: key, cached: cached, fallbackURL: url, now: context.now)
      return cached != .html
    case .pendingDisappear(let oldId, let url, _):
      if oldId == socket.identity {
        tracks[key]?.phase = .running(identity: oldId, url: url)
        return false
      }
      replaceRunningTrack(socket, key: key, cached: cached, fallbackURL: url, now: context.now)
      return cached != .html
    }
  }

  private mutating func evaluateAppearDebounce(
    key: BrowserLiveObservedKey,
    cached: CachedProbe?,
    context: ScanContext,
    probesToRun: inout [ProbeRequest]
  ) {
    guard let current = tracks[key],
      case .pendingAppear(let identity, let addresses, let since) = current.phase,
      context.now - since >= config.appearDebounce
    else { return }

    if cached == .html {
      if let url = BrowserLivePortFilter.serverURL(displayHost: key.displayHost, port: key.port) {
        tracks[key]?.phase = .running(identity: identity, url: url)
      } else {
        tracks.removeValue(forKey: key)
      }
      return
    }
    guard context.allowProbes, probesToRun.count < config.maxProbesPerScan else { return }
    if case .retryable(_, let nextRetryAt) = cached, context.now < nextRetryAt { return }
    tracks[key]?.phase = .probing(identity: identity, addresses: addresses, since: since)
    probesToRun.append(ProbeRequest(key: key, identity: identity, addresses: addresses))
  }

  private mutating func refreshSnapshot() -> Bool {
    var running: [BrowserLiveObservedServer] = []
    for (key, track) in tracks {
      switch track.phase {
      case .running(let identity, let url), .pendingDisappear(let identity, let url, _):
        running.append(
          BrowserLiveObservedServer(
            key: key, identity: identity, url: url, isBaseline: track.isBaseline))
      case .pendingAppear, .probing:
        break
      }
    }
    running.sort { $0.key < $1.key }
    let next = BrowserLiveObservedSnapshot(running: running)
    guard next != snapshot else { return false }
    snapshot = next
    return true
  }
}

extension BrowserLiveEngine {
  private mutating func resetTrack(
    _ socket: BrowserLiveListeningSocket,
    key: BrowserLiveObservedKey,
    now: TimerClock.Instant
  ) {
    tracks[key] = ObservedTrack(
      isBaseline: false,
      phase: .pendingAppear(
        identity: socket.identity, addresses: socket.probeAddresses, since: now))
  }

  private mutating func replaceRunningTrack(
    _ socket: BrowserLiveListeningSocket,
    key: BrowserLiveObservedKey,
    cached: CachedProbe?,
    fallbackURL: URL,
    now: TimerClock.Instant
  ) {
    if cached == .html {
      tracks[key] = ObservedTrack(
        isBaseline: false,
        phase: .running(identity: socket.identity, url: fallbackURL))
    } else {
      resetTrack(socket, key: key, now: now)
    }
  }
}

extension BrowserLiveEngine {
  struct Config: Equatable, Sendable {
    let foregroundInterval: TimeInterval
    let backgroundVisibleInterval: TimeInterval
    let appearDebounce: TimeInterval
    let disappearDebounce: TimeInterval
    let retryDelays: [TimeInterval]
    let maxProbesPerScan: Int

    static let `default` = Config(
      foregroundInterval: 2.0,
      backgroundVisibleInterval: 5.0,
      appearDebounce: 0.8,
      disappearDebounce: 1.0,
      retryDelays: [2.0, 4.0, 8.0],
      maxProbesPerScan: 8)
  }

  struct ProbeRequest: Equatable, Sendable {
    let key: BrowserLiveObservedKey
    let identity: BrowserLiveProcessIdentity
    let addresses: [BrowserLiveProbeAddress]
  }

  struct ProbeOutcome: Equatable, Sendable {
    let key: BrowserLiveObservedKey
    let identity: BrowserLiveProcessIdentity
    let result: BrowserLiveProbeResult
  }

  struct ScanUpdate: Equatable, Sendable {
    let probesToRun: [ProbeRequest]
    let snapshot: BrowserLiveObservedSnapshot
    let didSnapshotChange: Bool
  }

  struct ProbeApplyResult: Equatable, Sendable {
    let snapshot: BrowserLiveObservedSnapshot
    let didSnapshotChange: Bool
  }
}
