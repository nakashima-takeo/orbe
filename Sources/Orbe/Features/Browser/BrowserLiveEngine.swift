import Darwin
import Foundation

/// workspace 非依存の OS 観測状態機械。
/// 出現／消失デバウンス・無停止置換検証・`(identity, port)` 判定キャッシュ・worktree ルート別の `baseline` 判定・
/// `.retryable` 指数バックオフ再試行・単一タイマー用の最早期限計算を担う。
struct BrowserLiveEngine: Sendable {
  struct ProbeCacheKey: Hashable, Sendable {
    let identity: BrowserLiveProcessIdentity
    let port: UInt16
  }

  enum CachedProbe: Equatable, Sendable {
    case html(resolvedHost: String?)
    case nonHTML
    case retryable(attempts: Int, nextRetryAt: TimerClock.Instant)
  }

  struct RunningState: Equatable, Sendable {
    let identity: BrowserLiveProcessIdentity
    let displayHost: String
    let url: URL
  }

  struct CandidateState: Equatable, Sendable {
    let identity: BrowserLiveProcessIdentity
    let displayHost: String
    let addresses: [BrowserLiveProbeAddress]
    let since: TimerClock.Instant
  }

  enum TrackPhase: Equatable, Sendable {
    case pendingAppear(CandidateState)
    case probing(CandidateState)
    case running(RunningState)
    case pendingDisappear(RunningState, since: TimerClock.Instant)
    case replacingPendingAppear(
      previous: RunningState,
      originalMissingSince: TimerClock.Instant?,
      candidate: CandidateState)
    case replacingProbing(
      previous: RunningState,
      originalMissingSince: TimerClock.Instant?,
      candidate: CandidateState)
  }

  struct ObservedTrack: Equatable, Sendable {
    /// 対象 worktree ルートの初回走査で生成された個体のみ `true`。非 HTML 確定・消滅で破棄される。
    let isBaseline: Bool
    var phase: TrackPhase
  }

  struct ScanContext {
    let now: TimerClock.Instant
    let allowProbes: Bool
  }

  let config: Config
  var tracks: [BrowserLiveObservedKey: ObservedTrack] = [:]
  var probeCache: [ProbeCacheKey: CachedProbe] = [:]
  private var watchedRoots: Set<String>?
  private(set) var baselinedRoots: Set<String> = []
  private var lastScanAt: TimerClock.Instant?
  var snapshot: BrowserLiveObservedSnapshot = .empty

  init(config: Config = .default) {
    self.config = config
  }

  var cachedProbeCount: Int { probeCache.count }

  /// 稼働中（消失デバウンス中・置換検証中を含む）トラックの代表 PID 対応表。
  var preferredPIDsByKey: [BrowserLiveObservedKey: pid_t] {
    var result: [BrowserLiveObservedKey: pid_t] = [:]
    for (key, track) in tracks {
      switch track.phase {
      case .running(let state), .pendingDisappear(let state, _):
        result[key] = state.identity.pid
      case .replacingPendingAppear(_, _, let candidate), .replacingProbing(_, _, let candidate):
        result[key] = candidate.identity.pid
      case .pendingAppear, .probing:
        break
      }
    }
    return result
  }

  /// 監視対象 worktree ルート集合を更新し、対象外となったルートの baseline 記録とトラックを除去する。
  @discardableResult
  mutating func updateWatchedRoots(_ roots: Set<String>) -> Bool {
    watchedRoots = roots
    baselinedRoots.formIntersection(roots)
    tracks = tracks.filter { roots.contains($0.key.worktreeRoot) }
    return refreshSnapshot()
  }

  /// 停止等で破棄された進行中プローブのトラックを待機フェーズへ巻き戻す。
  mutating func cancelInFlightProbes() {
    for (key, track) in tracks {
      switch track.phase {
      case .probing(let candidate):
        tracks[key]?.phase = .pendingAppear(candidate)
      case .replacingProbing(let previous, let originalMissingSince, let candidate):
        tracks[key]?.phase = .replacingPendingAppear(
          previous: previous,
          originalMissingSince: originalMissingSince,
          candidate: candidate)
      case .pendingAppear, .running, .pendingDisappear, .replacingPendingAppear:
        break
      }
    }
  }

  mutating func ingestScan(
    _ sockets: [BrowserLiveListeningSocket],
    scannedRoots: Set<String>? = nil,
    now: TimerClock.Instant,
    allowProbes: Bool = true
  ) -> ScanUpdate {
    lastScanAt = now
    let context = ScanContext(now: now, allowProbes: allowProbes)
    let filteredSockets: [BrowserLiveListeningSocket] =
      if let watchedRoots {
        sockets.filter { watchedRoots.contains($0.worktreeRoot) }
      } else {
        sockets
      }

    var socketsByKey: [BrowserLiveObservedKey: BrowserLiveListeningSocket] = [:]
    var aliveCacheKeys: Set<ProbeCacheKey> = []
    for socket in filteredSockets {
      socketsByKey[socket.observedKey] = socket
      aliveCacheKeys.insert(ProbeCacheKey(identity: socket.identity, port: socket.port))
    }

    expireMissingTracks(presentKeys: Set(socketsByKey.keys), now: now)

    var probesToRun: [ProbeRequest] = []
    for key in socketsByKey.keys.sorted() {
      guard let socket = socketsByKey[key] else { continue }
      reconcileObservedSocket(socket, key: key, context: context, probesToRun: &probesToRun)
    }

    for (key, track) in tracks {
      switch track.phase {
      case .running(let state), .pendingDisappear(let state, _),
        .replacingPendingAppear(let state, _, _), .replacingProbing(let state, _, _):
        aliveCacheKeys.insert(ProbeCacheKey(identity: state.identity, port: key.port))
      case .pendingAppear, .probing:
        break
      }
    }
    probeCache = probeCache.filter { aliveCacheKeys.contains($0.key) }

    let completedRoots = scannedRoots ?? Set(filteredSockets.map(\.worktreeRoot))
    if let watchedRoots {
      baselinedRoots.formUnion(completedRoots.intersection(watchedRoots))
    } else {
      baselinedRoots.formUnion(completedRoots)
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
        let candidate = Self.probingCandidate(in: track.phase),
        candidate.identity == outcome.identity
      else { continue }
      let cacheKey = ProbeCacheKey(identity: outcome.identity, port: outcome.key.port)
      switch outcome.result {
      case .html(let resolvedHost):
        probeCache[cacheKey] = .html(resolvedHost: resolvedHost)
        if let state = Self.makeRunningState(
          identity: outcome.identity,
          socketHost: candidate.displayHost,
          resolvedHost: resolvedHost,
          addresses: candidate.addresses,
          port: outcome.key.port)
        {
          tracks[outcome.key]?.phase = .running(state)
        } else {
          tracks.removeValue(forKey: outcome.key)
        }
      case .nonHTML:
        probeCache[cacheKey] = .nonHTML
        tracks.removeValue(forKey: outcome.key)
      case .retryable:
        recordRetryable(key: outcome.key, cacheKey: cacheKey, candidate: candidate, now: now)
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
      case .pendingAppear(let candidate), .replacingPendingAppear(_, _, let candidate):
        let appearAt = candidate.since + config.appearDebounce
        let cacheKey = ProbeCacheKey(identity: candidate.identity, port: key.port)
        let deadline: TimerClock.Instant
        if case .retryable(_, let retryAt) = probeCache[cacheKey] {
          deadline = max(appearAt, retryAt)
        } else {
          deadline = appearAt
        }
        if deadline > now {
          earliest = min(earliest, deadline)
        }
      case .pendingDisappear(_, let since):
        let disappearAt = since + config.disappearDebounce
        if disappearAt > now {
          earliest = min(earliest, disappearAt)
        }
      case .probing, .replacingProbing, .running:
        break
      }
    }
    return earliest
  }
}
