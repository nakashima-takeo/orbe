import Foundation
import Observation

@MainActor
@Observable
final class HarnessModelProbeStore {
  struct ProbeKey: Hashable {
    let kind: HarnessAgentKind
    let customAdapterCommand: String?
    let cwd: String?

    init(_ source: HarnessProbeSource) {
      kind = source.kind
      customAdapterCommand = source.customAdapterCommand
      cwd = source.cwd
    }
  }

  struct RunningProbe {
    let serial: UInt64
    let initialSource: HarnessProbeSource
    var settledSource: HarnessProbeSource?
    var requestingWorkspaces: Set<UUID> = []
    var hasUnscopedRequester = false
    var validity: HarnessCacheValidityScope = .all
    let task: Task<HarnessModelProbeResponse, Never>

    var hasRequesters: Bool { hasUnscopedRequester || !requestingWorkspaces.isEmpty }

    func isExpired(for workspaceId: UUID?) -> Bool {
      !validity.contains(workspaceId)
    }

    mutating func addRequester(workspaceId: UUID?) {
      if let workspaceId {
        requestingWorkspaces.insert(workspaceId)
      } else {
        hasUnscopedRequester = true
      }
    }
  }

  struct ConnectedEffortQuery: Equatable, Sendable {
    let openingEffort: String?
  }

  struct EffortQuery {
    let kind: HarnessAgentKind
    let workspaceId: UUID?
    let customAdapterCommand: String?
    let task: Task<String?, Never>
  }

  var installWaiters: [UUID: HarnessProbeSource] = [:]
  var statuses: [(source: HarnessProbeSource, status: HarnessModelProbeStatus)] = []
  var cacheRevision: UInt64 = 0
  private(set) var isTerminating = false

  @ObservationIgnored
  var customAdapterCommandProvider: @MainActor (HarnessAgentKind) -> String? = { _ in nil }
  @ObservationIgnored
  var probeSourceProvider: @MainActor (HarnessAgentKind, String?, UUID?) -> HarnessProbeSource? = {
    HarnessProbeSource(kind: $0, workspaceId: $2, customAdapterCommand: $1)
  }
  @ObservationIgnored var settleShellPATH: @Sendable () -> Void = {}
  @ObservationIgnored var isAdapterMutating: @MainActor (HarnessAgentKind) -> Bool = { _ in false }
  @ObservationIgnored
  var installTask: @MainActor (HarnessAgentKind) -> Task<Void, Never>? = { _ in nil }
  @ObservationIgnored
  var liveModelChoice: @MainActor (HarnessProbeSource) -> HarnessModelChoice? = { _ in nil }
  @ObservationIgnored
  var cachedModelChoice: @MainActor (HarnessProbeSource) -> HarnessModelChoice? = { _ in nil }
  @ObservationIgnored
  var commitModelCache:
    @MainActor (
      HarnessModelChoice, HarnessModelCacheOrigin, HarnessProbeSource, HarnessCacheValidityScope
    ) -> HarnessModelCacheCommitResult = { _, _, _, _ in .failed }

  @ObservationIgnored var effortCatalog = HarnessEffortCatalog()
  @ObservationIgnored var canLaunchCLI: @MainActor (_ folder: String) -> Bool = { _ in false }

  @ObservationIgnored let provider: any HarnessModelProbeProvider
  @ObservationIgnored var runningProbes: [ProbeKey: RunningProbe] = [:]
  @ObservationIgnored var inFlight: [UInt64: Task<HarnessModelProbeResponse, Never>] = [:]
  @ObservationIgnored var effortQueries: [UInt64: EffortQuery] = [:]
  @ObservationIgnored var nextSerial: UInt64 = 0
  @ObservationIgnored var activeProbeCounts: [HarnessAgentKind: Int] = [:]

  init(provider: any HarnessModelProbeProvider) {
    self.provider = provider
  }

  func status(for kind: HarnessAgentKind) -> HarnessModelProbeStatus {
    guard let source = probeSourceProvider(kind, customAdapterCommandProvider(kind), nil) else {
      return .idle
    }
    return status(for: source)
  }

  func status(for source: HarnessProbeSource) -> HarnessModelProbeStatus {
    if installWaiters.values.contains(where: { $0.hasSameTarget(as: source) }) { return .fetching }
    return statuses.first { $0.source.hasSameTarget(as: source) }?.status ?? .idle
  }

  func statuses(for source: (HarnessAgentKind) -> HarnessProbeSource?) -> [HarnessAgentKind:
    HarnessModelProbeStatus]
  {
    Dictionary(
      uniqueKeysWithValues: HarnessAgentKind.allCases.map { kind in
        (kind, source(kind).map { status(for: $0) } ?? status(for: kind))
      })
  }

  func setStatus(_ status: HarnessModelProbeStatus, for source: HarnessProbeSource) {
    statuses.removeAll { $0.source.hasSameTarget(as: source) }
    if status != .idle { statuses.append((source, status)) }
  }

  var hasActiveProbes: Bool { !activeProbeCounts.isEmpty }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    activeProbeCounts[kind] != nil
  }

  func fetchModels(
    from initialSource: HarnessProbeSource, condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResponse {
    let source: HarnessProbeSource
    let key: ProbeKey
    switch await resolveRunningProbe(for: initialSource, key: ProbeKey(initialSource)) {
    case .resolved(let existing): return existing
    case .proceed(let resolvedSource, let resolvedKey):
      source = resolvedSource
      key = resolvedKey
    }
    func respond(_ result: HarnessModelProbeResult) -> HarnessModelProbeResponse {
      HarnessModelProbeResponse(source: source, result: result)
    }
    let kind = source.kind
    guard needsProbe(for: source, condition: condition) else {
      clearFailure(for: source)
      return respond(
        .alreadyAvailable(
          liveModelChoice(source) ?? cachedModelChoice(source),
          efforts: effortCatalog.fetchedCandidates(for: source)))
    }
    guard !isAdapterMutating(kind) else {
      if status(for: source) != .fetching {
        setStatus(.failed(HarnessMessages.modelProbeAdapterMutating), for: source)
      }
      return respond(.failed(HarnessMessages.modelProbeAdapterMutating))
    }
    if let previous = runningProbes[key] {
      previous.task.cancel()
      setStatus(.idle, for: previous.initialSource)
      if let settled = previous.settledSource { setStatus(.idle, for: settled) }
    }
    beginProbe(kind)
    setStatus(.fetching, for: source)
    nextSerial &+= 1
    let serial = nextSerial
    let provider = self.provider
    let startedAt = ContinuousClock.now
    let task = Task { @MainActor [weak self] () -> HarnessModelProbeResponse in
      let settled = await self?.settledSource(of: source, serial: serial)
      let target = settled ?? source
      let outcome: HarnessModelProbeOutcome =
        settled == nil
        ? .failed(HarnessMessages.modelProbeCancelled) : await provider.fetchModels(from: target)
      let result = self?.finishProbe(
        from: target, key: key, serial: serial, startedAt: startedAt, outcome: outcome)
      return HarnessModelProbeResponse(
        source: target, result: result ?? .failed(HarnessMessages.modelProbeTerminating))
    }
    var running = RunningProbe(
      serial: serial, initialSource: source, settledSource: kind == .agy ? nil : source,
      task: task)
    running.addRequester(workspaceId: source.workspaceId)
    runningProbes[key] = running
    inFlight[serial] = task
    return await .joined(by: source, task: task)
  }

  func fetchModelsAfterInstall(
    for kind: HarnessAgentKind, customAdapterCommand: String?? = nil,
    workspaceId: UUID? = nil, cwd: String? = nil, condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResponse {
    let command = customAdapterCommand ?? customAdapterCommandProvider(kind)
    let source =
      probeSourceProvider(kind, command, workspaceId)?.inDirectory(cwd)
      ?? HarnessProbeSource(kind: kind, workspaceId: workspaceId, customAdapterCommand: command)
    guard !isTerminating, let install = installTask(kind) else {
      return await fetchModels(from: source, condition: condition)
    }
    guard !Task.isCancelled else {
      return .init(source: source, result: .failed(HarnessMessages.modelProbeCancelled))
    }
    let waiter = UUID()
    installWaiters[waiter] = source
    do {
      try await HarnessTaskWait.value(of: install)
    } catch {
      installWaiters.removeValue(forKey: waiter)
      return .init(source: source, result: .failed(HarnessMessages.modelProbeCancelled))
    }
    guard installWaiters.removeValue(forKey: waiter) != nil,
      let current = probeSourceProvider(kind, command, workspaceId)
    else {
      return .init(source: source, result: .invalidated)
    }
    return await fetchModels(from: current.inDirectory(cwd), condition: condition)
  }

  func fetchCLIEffort(
    for kind: HarnessAgentKind,
    model: String,
    folder: String,
    customAdapterCommand: String?? = nil, workspaceId: UUID? = nil,
    fallback: HarnessEffortCandidates? = nil,
    connected: ConnectedEffortQuery? = nil
  ) async -> String? {
    let command = customAdapterCommand ?? customAdapterCommandProvider(kind)
    guard let source = probeSourceProvider(kind, command, workspaceId) else { return nil }
    let target = source.inDirectory(folder)
    let candidates =
      (connected != nil
        ? effortCatalog.connectedCandidates(for: target, model: model)
        : effortCatalog.candidates(for: target, model: model))
      ?? fallback
    guard candidates?.options.isEmpty != true else { return nil }
    let query = HarnessCLIEffortQuery(
      kind: kind, model: model, cwd: folder, options: candidates?.options ?? [],
      recommended: candidates?.recommended)
    guard query.params != nil else {
      let opening =
        if let connected {
          connected.openingEffort
        } else {
          effortCatalog.openingEffort(for: target)
        }
      return query.value(atOpening: opening)
    }
    guard !isTerminating, !isAdapterMutating(kind), canLaunchCLI(folder) else { return nil }
    beginProbe(kind)
    nextSerial &+= 1
    let serial = nextSerial
    let task = Task { @MainActor [weak self, provider] () -> String? in
      let value = await provider.fetchCLIEffort(
        query, customAdapterCommand: command,
        canLaunch: { [weak self] in self?.canLaunchCLI(folder) ?? false })
      self?.endProbe(kind)
      self?.effortQueries[serial] = nil
      return Task.isCancelled ? nil : value
    }
    effortQueries[serial] = EffortQuery(
      kind: kind, workspaceId: workspaceId, customAdapterCommand: command, task: task)
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func clearFailure(for source: HarnessProbeSource) {
    if case .failed = status(for: source) { setStatus(.idle, for: source) }
  }

  func invalidateAdapterConfiguration(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all
  ) {
    let scopedTarget = scope.scopedTarget
    if scope != .installation {
      installWaiters = installWaiters.filter { _, source in
        guard source.kind == kind else { return true }
        if let target = scopedTarget {
          let matchesWorkspace =
            source.workspaceId.map(target.workspaces.contains) ?? target.includeUnscoped
          return !matchesWorkspace || !target.commands.includes(source.customAdapterCommand)
        }
        return false
      }
    }
    invalidateRunningProbes(for: kind, scope: scope)
    for query in effortQueries.values where query.kind == kind {
      if let target = scopedTarget {
        let matchesWorkspace =
          query.workspaceId.map(target.workspaces.contains) ?? target.includeUnscoped
        guard matchesWorkspace, target.commands.includes(query.customAdapterCommand) else {
          continue
        }
      }
      query.task.cancel()
    }
    statuses.removeAll { item in
      guard item.source.kind == kind, item.status != .fetching else { return false }
      if let target = scopedTarget {
        let matchesWorkspace =
          item.source.workspaceId.map(target.workspaces.contains) ?? target.includeUnscoped
        return matchesWorkspace && target.commands.includes(item.source.customAdapterCommand)
      }
      return true
    }
    effortCatalog.markUnfetched(for: kind, scope: scope)
  }

  func markTerminating() {
    guard !isTerminating else { return }
    isTerminating = true
    installWaiters.removeAll()
    runningProbes.removeAll()
    for task in inFlight.values {
      task.cancel()
    }
    for query in effortQueries.values {
      query.task.cancel()
    }
  }

  func cancelAllAndWait() async {
    markTerminating()
    for task in Array(inFlight.values) {
      _ = await task.value
    }
    for query in Array(effortQueries.values) {
      _ = await query.task.value
    }
  }

  func forceImmediateShutdownForExit() {
    markTerminating()
    provider.signalImmediateStopAll()
  }
}
