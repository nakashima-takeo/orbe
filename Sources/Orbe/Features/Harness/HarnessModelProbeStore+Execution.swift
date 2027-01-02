import Foundation

extension HarnessModelProbeStore {
  func resolveRunningProbe(
    for source: HarnessProbeSource, key: ProbeKey
  ) async -> HarnessModelProbeResponse? {
    while true {
      guard !isTerminating else {
        return .init(source: source, result: .failed(HarnessMessages.modelProbeTerminating))
      }
      guard var running = runningProbes[key],
        running.settledSource?.hasSameTarget(as: source) != false
      else { return nil }
      if !running.isExpired(for: source.workspaceId) {
        running.addRequester(workspaceId: source.workspaceId)
        runningProbes[key] = running
        return await .joined(by: source, task: running.task)
      }
      guard (try? await HarnessTaskWait.value(of: running.task)) != nil else {
        return .init(source: source, result: .failed(HarnessMessages.modelProbeCancelled))
      }
      guard !isTerminating else {
        return .init(source: source, result: .failed(HarnessMessages.modelProbeTerminating))
      }
      let current = probeSourceProvider(
        source.kind, source.customAdapterCommand, source.workspaceId
      )?.inDirectory(source.cwd)
      guard let current, current.hasSameConfiguration(as: source),
        (source.kind == .agy && source.agyModels == nil) || current.hasSameTarget(as: source)
      else {
        return .init(source: source, result: .failed(HarnessMessages.modelProbeCancelled))
      }
    }
  }

  func invalidateRunningProbes(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope
  ) {
    for (key, var running) in runningProbes where key.kind == kind {
      switch scope {
      case .all, .installation:
        cancelRunningProbe(running, key: key)
      case .workspaces(let ids, let includeUnscoped, _, let commands):
        guard commands.includes(key.customAdapterCommand) else { continue }
        running.requestingWorkspaces.subtract(ids)
        running.expiredWorkspaces.formUnion(ids)
        if includeUnscoped {
          running.hasUnscopedRequester = false
          running.expiredUnscoped = true
        }
        if running.hasRequesters {
          runningProbes[key] = running
        } else {
          cancelRunningProbe(running, key: key)
        }
      }
    }
  }

  private func cancelRunningProbe(_ running: RunningProbe, key: ProbeKey) {
    runningProbes[key] = nil
    running.task.cancel()
    setStatus(.idle, for: running.initialSource)
    if let settled = running.settledSource { setStatus(.idle, for: settled) }
  }

  func finishProbe(
    from source: HarnessProbeSource,
    key: ProbeKey,
    serial: UInt64,
    startedAt: ContinuousClock.Instant,
    outcome: HarnessModelProbeOutcome
  ) -> HarnessModelProbeResult {
    let kind = source.kind
    endProbe(kind)
    inFlight[serial] = nil
    let running = runningProbes[key]
    let isCurrent = running?.serial == serial
    let expiredWorkspaces = running?.expiredWorkspaces ?? []
    let expiredUnscoped = running?.expiredUnscoped ?? false
    if isCurrent { runningProbes[key] = nil }
    guard !isTerminating, !Task.isCancelled, isCurrent else {
      return .failed(HarnessMessages.modelProbeCancelled)
    }
    let current = probeSourceProvider(kind, source.customAdapterCommand, source.workspaceId)
    guard current?.inDirectory(source.cwd).hasSameTarget(as: source) == true else {
      setStatus(.idle, for: source)
      return .failed(HarnessMessages.modelProbeCancelled)
    }
    switch outcome {
    case .fetched(let choice, let origin, let efforts):
      let confirmed = effortCatalog.recordFetched(
        efforts, for: kind, startedAt: startedAt, source: source,
        expiredWorkspaces: expiredWorkspaces, expiredUnscoped: expiredUnscoped)
      return finishFetched(
        from: source, choice: choice, origin: origin, efforts: confirmed,
        expired: (expiredWorkspaces, expiredUnscoped))
    case .unavailable(let message), .failed(let message):
      let sanitized = HarnessTextSanitizer.sanitizeErrorMessage(
        message, fallback: HarnessMessages.modelProbeInvalidResponse)
      let key: L10nKey?
      if case .unavailable = outcome, case .unsupportedCustomCommand = source.agyModels {
        key = .harnessModelProbeUnknownTarget
      } else {
        key = nil
      }
      setStatus(.failed(sanitized, key: key), for: source)
      return .failed(sanitized, key: key)
    }
  }

  private func finishFetched(
    from source: HarnessProbeSource,
    choice: HarnessModelChoice,
    origin: HarnessModelCacheOrigin,
    efforts: [String: HarnessEffortCandidates],
    expired: (workspaces: Set<UUID>, unscoped: Bool)
  ) -> HarnessModelProbeResult {
    switch commitModelCache(choice, origin, source, expired.workspaces, expired.unscoped) {
    case .saved:
      cacheRevision &+= 1
    case .preservedAuthoritative:
      break
    case .failed:
      setStatus(.failed(HarnessMessages.modelProbeSaveFailed), for: source)
      return .failed(HarnessMessages.modelProbeSaveFailed)
    }
    setStatus(.idle, for: source)
    return .fetched(choice, origin: origin, efforts: efforts)
  }

  func beginProbe(_ kind: HarnessAgentKind) {
    activeProbeCounts[kind, default: 0] += 1
  }

  func endProbe(_ kind: HarnessAgentKind) {
    let remaining = (activeProbeCounts[kind] ?? 1) - 1
    activeProbeCounts[kind] = remaining > 0 ? remaining : nil
  }

  func settledSource(
    of source: HarnessProbeSource, serial: UInt64
  ) async -> HarnessProbeSource? {
    guard source.kind == .agy else { return source }
    let settling = Task.detached { [settleShellPATH] in settleShellPATH() }
    guard (try? await HarnessTaskWait.value(of: settling)) != nil,
      let current = probeSourceProvider(
        source.kind, source.customAdapterCommand, source.workspaceId)
    else { return nil }
    var settled = source
    settled.agyModels = current.inDirectory(source.cwd).agyModels
    let key = ProbeKey(source)
    if runningProbes[key]?.serial == serial {
      runningProbes[key]?.settledSource = settled
      if !source.hasSameTarget(as: settled) {
        setStatus(.idle, for: source)
        setStatus(.fetching, for: settled)
      }
    }
    return settled
  }

  func needsProbe(
    for source: HarnessProbeSource, condition: HarnessModelProbeCondition
  ) -> Bool {
    return switch condition {
    case .always:
      true
    case .modelsMissing:
      liveModelChoice(source) == nil && cachedModelChoice(source)?.options.isEmpty != false
    case .effortsMissing(let model):
      effortCatalog.fetchedCandidates(for: source)[model] == nil
    case .modelsOrEffortsMissing:
      needsProbe(for: source, condition: .modelsMissing)
        || effortCatalog.fetchedCandidates(for: source).isEmpty
    }
  }
}
