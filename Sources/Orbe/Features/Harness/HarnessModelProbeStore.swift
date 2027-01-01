import Foundation
import Observation

@MainActor
@Observable
final class HarnessModelProbeStore {
  private struct ProbeKey: Hashable {
    let kind: HarnessAgentKind
    let customAdapterCommand: String?
    let cwd: String?

    init(_ source: HarnessProbeSource) {
      kind = source.kind
      customAdapterCommand = source.customAdapterCommand
      cwd = source.cwd
    }
  }

  private struct RunningProbe {
    let serial: UInt64
    var settledSource: HarnessProbeSource?
    let task: Task<HarnessModelProbeResponse, Never>
  }

  private struct EffortQuery {
    let kind: HarnessAgentKind
    let task: Task<String?, Never>
  }

  private var installWaiters: [UUID: HarnessProbeSource] = [:]
  private var statuses: [(source: HarnessProbeSource, status: HarnessModelProbeStatus)] = []
  private(set) var cacheRevision: UInt64 = 0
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
      HarnessModelChoice, HarnessModelCacheOrigin, HarnessProbeSource
    ) -> HarnessModelCacheCommitResult = { _, _, _ in .failed }

  @ObservationIgnored var effortCatalog = HarnessEffortCatalog()
  @ObservationIgnored var canLaunchCLI: @MainActor (_ folder: String) -> Bool = { _ in false }

  @ObservationIgnored private let provider: any HarnessModelProbeProvider
  @ObservationIgnored private var runningProbes: [ProbeKey: RunningProbe] = [:]
  @ObservationIgnored private var inFlight: [UInt64: Task<HarnessModelProbeResponse, Never>] = [:]
  @ObservationIgnored private var effortQueries: [UInt64: EffortQuery] = [:]
  @ObservationIgnored private var nextSerial: UInt64 = 0
  @ObservationIgnored private var activeProbeCounts: [HarnessAgentKind: Int] = [:]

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

  private func setStatus(_ status: HarnessModelProbeStatus, for source: HarnessProbeSource) {
    statuses.removeAll { $0.source.hasSameTarget(as: source) }
    if status != .idle { statuses.append((source, status)) }
  }

  var hasActiveProbes: Bool { !activeProbeCounts.isEmpty }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    activeProbeCounts[kind] != nil
  }

  func fetchModels(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?? = nil,
    workspaceId: UUID? = nil,
    condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResult {
    let command = customAdapterCommand ?? customAdapterCommandProvider(kind)
    guard !isTerminating, let source = probeSourceProvider(kind, command, workspaceId) else {
      return .failed(HarnessMessages.modelProbeTerminating)
    }
    return await fetchModels(from: source, condition: condition).result
  }

  func fetchModels(
    from source: HarnessProbeSource, condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResponse {
    func respond(_ result: HarnessModelProbeResult) -> HarnessModelProbeResponse {
      HarnessModelProbeResponse(source: source, result: result)
    }
    guard !isTerminating else { return respond(.failed(HarnessMessages.modelProbeTerminating)) }
    let kind = source.kind
    let key = ProbeKey(source)
    let running = runningProbes[key]
    if let running, running.settledSource?.hasSameTarget(as: source) != false {
      return await response(to: source, from: running.task)
    }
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
    running?.task.cancel()
    if let previous = running?.settledSource { setStatus(.idle, for: previous) }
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
    runningProbes[key] = RunningProbe(
      serial: serial, settledSource: kind == .agy ? nil : source, task: task)
    inFlight[serial] = task
    return await response(to: source, from: task)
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
    let waiter = UUID()
    installWaiters[waiter] = source
    let task = Task { @MainActor [weak self] () -> HarnessModelProbeResponse in
      await install.value
      guard let self else { return .init(source: source, result: .invalidated) }
      self.installWaiters[waiter] = nil
      guard let current = self.probeSourceProvider(kind, command, workspaceId) else {
        return .init(source: source, result: .invalidated)
      }
      return await self.fetchModels(from: current.inDirectory(cwd), condition: condition)
    }
    return await response(to: source, from: task)
  }

  func fetchCLIEffort(
    for kind: HarnessAgentKind,
    model: String,
    folder: String,
    customAdapterCommand: String?? = nil
  ) async -> String? {
    let command = customAdapterCommand ?? customAdapterCommandProvider(kind)
    guard let source = probeSourceProvider(kind, command, nil) else { return nil }
    let candidates = effortCatalog.candidates(for: source.inDirectory(folder), model: model)
    guard candidates?.options.isEmpty != true else { return nil }
    let query = HarnessCLIEffortQuery(
      kind: kind, model: model, cwd: folder, options: candidates?.options ?? [],
      recommended: candidates?.recommended)
    guard query.params != nil else {
      return query.value(atOpening: effortCatalog.openingEffort(for: kind))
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
    effortQueries[serial] = EffortQuery(kind: kind, task: task)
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
    for (key, running) in runningProbes where key.kind == kind {
      runningProbes[key] = nil
      running.task.cancel()
    }
    for query in effortQueries.values where query.kind == kind {
      query.task.cancel()
    }
    statuses.removeAll { item in
      guard item.source.kind == kind else { return false }
      if case .workspace(let id, _, _) = scope, item.status != .fetching {
        return item.source.workspaceId == id
      }
      return true
    }
    effortCatalog.markUnfetched(for: kind, scope: scope)
  }

  func markTerminating() {
    guard !isTerminating else { return }
    isTerminating = true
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

extension HarnessModelProbeStore {
  private func finishProbe(
    from source: HarnessProbeSource,
    key: ProbeKey,
    serial: UInt64,
    startedAt: ContinuousClock.Instant,
    outcome: HarnessModelProbeOutcome
  ) -> HarnessModelProbeResult {
    let kind = source.kind
    endProbe(kind)
    inFlight[serial] = nil
    let isCurrent = runningProbes[key]?.serial == serial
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
        efforts, for: kind, startedAt: startedAt, source: source)
      return finishFetched(from: source, choice: choice, origin: origin, efforts: confirmed)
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
    efforts: [String: HarnessEffortCandidates]
  ) -> HarnessModelProbeResult {
    switch commitModelCache(choice, origin, source) {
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

  private func beginProbe(_ kind: HarnessAgentKind) {
    activeProbeCounts[kind, default: 0] += 1
  }

  private func endProbe(_ kind: HarnessAgentKind) {
    let remaining = (activeProbeCounts[kind] ?? 1) - 1
    activeProbeCounts[kind] = remaining > 0 ? remaining : nil
  }
}

extension HarnessModelProbeStore {
  private func settledSource(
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

  private func response(
    to source: HarnessProbeSource, from task: Task<HarnessModelProbeResponse, Never>
  ) async -> HarnessModelProbeResponse {
    guard let response = try? await HarnessTaskWait.value(of: task) else {
      return HarnessModelProbeResponse(
        source: source, result: .failed(HarnessMessages.modelProbeCancelled))
    }
    var answered = source
    answered.agyModels = response.source.agyModels
    return HarnessModelProbeResponse(source: answered, result: response.result)
  }

  private func needsProbe(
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
