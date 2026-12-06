import Foundation

/// `BrowserLiveEngine` の状態遷移・デバウンス評価・無停止置換検証・スナップショット構築。
extension BrowserLiveEngine {
  private struct ReplacementContext {
    let previous: RunningState
    let originalMissingSince: TimerClock.Instant?
    let isBaseline: Bool
  }

  mutating func recordRetryable(
    key: BrowserLiveObservedKey,
    cacheKey: ProbeCacheKey,
    candidate: CandidateState,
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
      tracks[key]?.phase = .pendingAppear(candidate)
    } else {
      probeCache[cacheKey] = .nonHTML
      tracks.removeValue(forKey: key)
    }
  }

  mutating func expireMissingTracks(
    presentKeys: Set<BrowserLiveObservedKey>,
    now: TimerClock.Instant
  ) {
    for key in tracks.keys where !presentKeys.contains(key) {
      guard let track = tracks[key] else { continue }
      switch track.phase {
      case .pendingAppear, .probing:
        tracks.removeValue(forKey: key)
      case .running(let state):
        tracks[key]?.phase = .pendingDisappear(state, since: now)
      case .pendingDisappear(_, let since):
        if now >= since + config.disappearDebounce {
          tracks.removeValue(forKey: key)
        }
      case .replacingPendingAppear(let previous, let originalMissingSince, _),
        .replacingProbing(let previous, let originalMissingSince, _):
        let missingSince = originalMissingSince ?? now
        if now >= missingSince + config.disappearDebounce {
          tracks.removeValue(forKey: key)
        } else {
          tracks[key]?.phase = .pendingDisappear(previous, since: missingSince)
        }
      }
    }
  }

  mutating func reconcileObservedSocket(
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
      let isBaseline = !baselinedRoots.contains(key.worktreeRoot)
      tracks[key] = ObservedTrack(
        isBaseline: isBaseline,
        phase: .pendingAppear(Self.makeCandidate(from: socket, since: context.now)))
      return true
    }
    switch existing.phase {
    case .pendingAppear(let candidate):
      if candidate.identity == socket.identity {
        tracks[key]?.phase = .pendingAppear(
          Self.makeCandidate(from: socket, since: candidate.since))
      } else {
        resetTrack(socket, key: key, now: context.now)
      }
      return true
    case .probing(let candidate):
      if candidate.identity == socket.identity {
        tracks[key]?.phase = .probing(Self.makeCandidate(from: socket, since: candidate.since))
        return false
      }
      resetTrack(socket, key: key, now: context.now)
      return true
    case .running(let state):
      if state.identity == socket.identity {
        refreshRunningPhase(key: key, socket: socket, cached: cached)
        return false
      }
      let replacement = ReplacementContext(
        previous: state, originalMissingSince: nil, isBaseline: existing.isBaseline)
      return beginReplacement(
        socket, key: key, replacement: replacement, cached: cached, now: context.now)
    case .pendingDisappear(let state, let missingSince):
      if state.identity == socket.identity {
        refreshRunningPhase(key: key, socket: socket, cached: cached)
        return false
      }
      let replacement = ReplacementContext(
        previous: state, originalMissingSince: missingSince, isBaseline: existing.isBaseline)
      return beginReplacement(
        socket, key: key, replacement: replacement, cached: cached, now: context.now)
    case .replacingPendingAppear(let previous, let originalMissingSince, let candidate):
      let input = ReplacingTrackInput(
        replacement: ReplacementContext(
          previous: previous, originalMissingSince: originalMissingSince,
          isBaseline: existing.isBaseline),
        candidate: candidate, isProbing: false)
      return updateReplacingTrack(
        socket, key: key, input: input, cached: cached, now: context.now)
    case .replacingProbing(let previous, let originalMissingSince, let candidate):
      let input = ReplacingTrackInput(
        replacement: ReplacementContext(
          previous: previous, originalMissingSince: originalMissingSince,
          isBaseline: existing.isBaseline),
        candidate: candidate, isProbing: true)
      return updateReplacingTrack(
        socket, key: key, input: input, cached: cached, now: context.now)
    }
  }

  private struct ReplacingTrackInput {
    let replacement: ReplacementContext
    let candidate: CandidateState
    let isProbing: Bool
  }

  private mutating func updateReplacingTrack(
    _ socket: BrowserLiveListeningSocket,
    key: BrowserLiveObservedKey,
    input: ReplacingTrackInput,
    cached: CachedProbe?,
    now: TimerClock.Instant
  ) -> Bool {
    if input.replacement.previous.identity == socket.identity {
      refreshRunningPhase(key: key, socket: socket, cached: cached)
      return false
    }
    if input.candidate.identity == socket.identity {
      let updated = Self.makeCandidate(from: socket, since: input.candidate.since)
      if input.isProbing {
        tracks[key]?.phase = .replacingProbing(
          previous: input.replacement.previous,
          originalMissingSince: input.replacement.originalMissingSince,
          candidate: updated)
        return false
      }
      tracks[key]?.phase = .replacingPendingAppear(
        previous: input.replacement.previous,
        originalMissingSince: input.replacement.originalMissingSince,
        candidate: updated)
      return true
    }
    return beginReplacement(
      socket, key: key, replacement: input.replacement, cached: cached, now: now)
  }

  private mutating func evaluateAppearDebounce(
    key: BrowserLiveObservedKey,
    cached: CachedProbe?,
    context: ScanContext,
    probesToRun: inout [ProbeRequest]
  ) {
    guard let current = tracks[key] else { return }
    let candidate: CandidateState
    let replacement: (previous: RunningState, originalMissingSince: TimerClock.Instant?)?
    switch current.phase {
    case .pendingAppear(let pending):
      candidate = pending
      replacement = nil
    case .replacingPendingAppear(let previous, let originalMissingSince, let pending):
      candidate = pending
      replacement = (previous, originalMissingSince)
    case .probing, .replacingProbing, .running, .pendingDisappear:
      return
    }
    guard context.now >= candidate.since + config.appearDebounce else { return }

    if case .html(let resolvedHost) = cached {
      if let state = Self.makeRunningState(
        identity: candidate.identity,
        socketHost: candidate.displayHost,
        resolvedHost: resolvedHost,
        addresses: candidate.addresses,
        port: key.port)
      {
        tracks[key]?.phase = .running(state)
      } else {
        tracks.removeValue(forKey: key)
      }
      return
    }
    guard context.allowProbes, probesToRun.count < config.maxProbesPerScan else { return }
    if case .retryable(_, let nextRetryAt) = cached, context.now < nextRetryAt { return }
    if let replacement {
      tracks[key]?.phase = .replacingProbing(
        previous: replacement.previous,
        originalMissingSince: replacement.originalMissingSince,
        candidate: candidate)
    } else {
      tracks[key]?.phase = .probing(candidate)
    }
    probesToRun.append(
      ProbeRequest(
        key: key,
        displayHost: candidate.displayHost,
        identity: candidate.identity,
        addresses: candidate.addresses))
  }

  mutating func refreshSnapshot() -> Bool {
    var running: [BrowserLiveObservedServer] = []
    for (key, track) in tracks {
      switch track.phase {
      case .running(let state), .pendingDisappear(let state, _),
        .replacingPendingAppear(let state, _, _), .replacingProbing(let state, _, _):
        running.append(
          BrowserLiveObservedServer(
            key: key,
            displayHost: state.displayHost,
            identity: state.identity,
            url: state.url,
            isBaseline: track.isBaseline))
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

  private mutating func resetTrack(
    _ socket: BrowserLiveListeningSocket,
    key: BrowserLiveObservedKey,
    now: TimerClock.Instant
  ) {
    tracks[key] = ObservedTrack(
      isBaseline: false,
      phase: .pendingAppear(Self.makeCandidate(from: socket, since: now)))
  }

  private mutating func refreshRunningPhase(
    key: BrowserLiveObservedKey,
    socket: BrowserLiveListeningSocket,
    cached: CachedProbe?
  ) {
    let resolvedHost: String? =
      if case .html(let host) = cached { host } else { nil }
    if let state = Self.makeRunningState(
      identity: socket.identity,
      socketHost: socket.displayHost,
      resolvedHost: resolvedHost,
      addresses: socket.probeAddresses,
      port: key.port)
    {
      tracks[key]?.phase = .running(state)
    } else {
      tracks.removeValue(forKey: key)
    }
  }

  private mutating func beginReplacement(
    _ socket: BrowserLiveListeningSocket,
    key: BrowserLiveObservedKey,
    replacement: ReplacementContext,
    cached: CachedProbe?,
    now: TimerClock.Instant
  ) -> Bool {
    if case .html(let resolvedHost) = cached {
      if let state = Self.makeRunningState(
        identity: socket.identity,
        socketHost: socket.displayHost,
        resolvedHost: resolvedHost,
        addresses: socket.probeAddresses,
        port: key.port)
      {
        tracks[key] = ObservedTrack(isBaseline: replacement.isBaseline, phase: .running(state))
      } else {
        tracks.removeValue(forKey: key)
      }
      return false
    }
    tracks[key] = ObservedTrack(
      isBaseline: replacement.isBaseline,
      phase: .replacingPendingAppear(
        previous: replacement.previous,
        originalMissingSince: replacement.originalMissingSince,
        candidate: Self.makeCandidate(from: socket, since: now)))
    return true
  }

  private static func makeCandidate(
    from socket: BrowserLiveListeningSocket,
    since: TimerClock.Instant
  ) -> CandidateState {
    CandidateState(
      identity: socket.identity,
      displayHost: socket.displayHost,
      addresses: socket.probeAddresses,
      since: since)
  }

  static func probingCandidate(in phase: TrackPhase) -> CandidateState? {
    switch phase {
    case .probing(let candidate), .replacingProbing(_, _, let candidate):
      return candidate
    case .pendingAppear, .running, .pendingDisappear, .replacingPendingAppear:
      return nil
    }
  }

  static func makeRunningState(
    identity: BrowserLiveProcessIdentity,
    socketHost: String,
    resolvedHost: String?,
    addresses: [BrowserLiveProbeAddress],
    port: UInt16
  ) -> RunningState? {
    let host: String
    if socketHost == "localhost",
      let resolvedHost,
      BrowserLivePortFilter.isStandardLoopbackHost(resolvedHost),
      addresses.contains(where: { $0.hostString == resolvedHost })
    {
      host = resolvedHost
    } else {
      host = socketHost
    }
    guard let url = BrowserLivePortFilter.serverURL(displayHost: host, port: port) else {
      return nil
    }
    return RunningState(identity: identity, displayHost: host, url: url)
  }
}
