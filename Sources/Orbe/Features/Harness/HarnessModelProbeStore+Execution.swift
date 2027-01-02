import Foundation

extension HarnessModelProbeStore {
  struct ConnectedEffortQuery: Equatable, Sendable {
    let openingEffort: String?
  }

  private struct FetchedCommit {
    let choice: HarnessModelChoice
    let origin: HarnessModelCacheOrigin
    let efforts: [String: HarnessEffortCandidates]
    let validity: HarnessCacheValidityScope
    let startedAt: ContinuousClock.Instant
  }

  enum RunningProbeResolution {
    case resolved(HarnessModelProbeResponse)
    case proceed(source: HarnessProbeSource, key: ProbeKey)
  }

  func resolveRunningProbe(
    for initialSource: HarnessProbeSource, key initialKey: ProbeKey
  ) async -> RunningProbeResolution {
    var source = initialSource
    var key = initialKey
    while true {
      guard !isTerminating else {
        return .resolved(
          .init(source: source, result: .failed(HarnessMessages.modelProbeTerminating)))
      }
      guard var running = runningProbes[key],
        running.settledSource?.hasSameTarget(as: source) != false
      else { return .proceed(source: source, key: key) }
      if !running.isExpired(for: source.workspaceId) {
        running.addRequester(workspaceId: source.workspaceId)
        runningProbes[key] = running
        return .resolved(await .joined(by: source, task: running.task))
      }
      guard (try? await HarnessTaskWait.value(of: running.task)) != nil else {
        return .resolved(
          .init(source: source, result: .failed(HarnessMessages.modelProbeCancelled)))
      }
      guard !isTerminating else {
        return .resolved(
          .init(source: source, result: .failed(HarnessMessages.modelProbeTerminating)))
      }
      let current = probeSourceProvider(
        source.kind, source.customAdapterCommand, source.workspaceId
      )?.inDirectory(source.cwd)
      let allowsUnresolvedAgyTransition: Bool =
        if source.kind == .agy {
          if case .command = source.agyModels { false } else { true }
        } else {
          false
        }
      guard let current, current.hasSameConfiguration(as: source),
        allowsUnresolvedAgyTransition || current.hasSameTarget(as: source)
      else {
        return .resolved(
          .init(source: source, result: .failed(HarnessMessages.modelProbeCancelled)))
      }
      source = current
      key = ProbeKey(current)
    }
  }

  func invalidateRunningProbes(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope
  ) {
    for (key, var running) in runningProbes where key.kind == kind {
      guard let target = scope.scopedTarget else {
        cancelRunningProbe(running, key: key)
        continue
      }
      guard target.commands.includes(key.customAdapterCommand) else { continue }
      running.validity.expire(for: scope)
      running.requestingWorkspaces = running.requestingWorkspaces.filter {
        running.validity.contains($0)
      }
      if !running.validity.contains(nil) { running.hasUnscopedRequester = false }
      if running.hasRequesters {
        runningProbes[key] = running
      } else {
        cancelRunningProbe(running, key: key)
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
    let validity = running?.validity ?? .all
    if isCurrent { runningProbes[key] = nil }
    guard !isTerminating, !Task.isCancelled, isCurrent else {
      return .failed(HarnessMessages.modelProbeCancelled)
    }
    var effectiveSource = source
    if !validity.contains(source.workspaceId) {
      effectiveSource.workspaceId =
        running?.requestingWorkspaces.sorted { $0.uuidString < $1.uuidString }.first
    }
    let current = probeSourceProvider(
      kind, effectiveSource.customAdapterCommand, effectiveSource.workspaceId)
    guard current?.inDirectory(effectiveSource.cwd).hasSameTarget(as: effectiveSource) == true
    else {
      setStatus(.idle, for: source)
      return .failed(HarnessMessages.modelProbeCancelled)
    }
    switch outcome {
    case .fetched(let choice, let origin, let efforts):
      let confirmed = effortCatalog.recordFetched(
        efforts, for: kind, startedAt: startedAt, source: effectiveSource, validity: validity)
      return finishFetched(
        from: effectiveSource,
        commit: FetchedCommit(
          choice: choice, origin: origin, efforts: confirmed,
          validity: validity, startedAt: startedAt))
    case .unavailable(let message), .failed(let message):
      let sanitized = HarnessTextSanitizer.sanitizeErrorMessage(
        message, fallback: HarnessMessages.modelProbeInvalidResponse)
      let key: L10nKey?
      if case .unavailable = outcome, case .unsupportedCustomCommand = source.agyModels {
        key = .harnessModelProbeUnknownTarget
      } else {
        key = nil
      }
      setStatus(.failed(sanitized, key: key), for: effectiveSource)
      return .failed(sanitized, key: key)
    }
  }

  private func finishFetched(
    from source: HarnessProbeSource,
    commit: FetchedCommit
  ) -> HarnessModelProbeResult {
    switch commitModelCache(
      commit.choice, commit.origin, source, commit.validity, commit.startedAt)
    {
    case .saved:
      cacheRevision &+= 1
    case .preservedAuthoritative:
      break
    case .failed:
      setStatus(.failed(HarnessMessages.modelProbeSaveFailed), for: source)
      return .failed(HarnessMessages.modelProbeSaveFailed)
    }
    setStatus(.idle, for: source)
    return .fetched(commit.choice, origin: commit.origin, efforts: commit.efforts)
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
