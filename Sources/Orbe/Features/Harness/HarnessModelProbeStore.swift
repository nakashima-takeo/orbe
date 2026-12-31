import Foundation
import Observation

enum HarnessModelProbeStatus: Equatable, Sendable {
  case idle
  case fetching
  case failed(String)
}

enum HarnessModelProbeCondition: Equatable, Sendable {
  case always
  case modelsMissing
  case effortsMissing(model: String)
  case modelsOrEffortsMissing
}

enum HarnessModelProbeResult: Equatable, Sendable {
  case fetched(
    HarnessModelChoice, origin: HarnessModelCacheOrigin = .acp,
    efforts: [String: HarnessEffortCandidates] = [:])
  case alreadyAvailable(HarnessModelChoice?, efforts: [String: HarnessEffortCandidates])
  case invalidated
  case failed(String)

  var failureReason: String? {
    switch self {
    case .failed(let reason): reason
    case .invalidated: HarnessMessages.modelProbeCancelled
    case .fetched, .alreadyAvailable: nil
    }
  }

  var efforts: [String: HarnessEffortCandidates]? {
    switch self {
    case .fetched(_, _, let efforts): efforts
    case .alreadyAvailable, .failed, .invalidated: nil
    }
  }
}

@MainActor
@Observable
final class HarnessModelProbeStore {
  private struct ProbeKey: Hashable {
    let kind: HarnessAgentKind
    let customAdapterCommand: String?

    init(_ source: HarnessProbeSource) {
      kind = source.kind
      customAdapterCommand = source.customAdapterCommand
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

  private(set) var statusByKind: [HarnessAgentKind: HarnessModelProbeStatus] = [:]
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
  var liveModelChoice: @MainActor (HarnessAgentKind) -> HarnessModelChoice? = { _ in nil }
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
  @ObservationIgnored private var kindsWaitingForInstall: Set<HarnessAgentKind> = []
  @ObservationIgnored private var inFlight: [UInt64: Task<HarnessModelProbeResponse, Never>] = [:]
  @ObservationIgnored private var effortQueries: [UInt64: EffortQuery] = [:]
  @ObservationIgnored private var nextSerial: UInt64 = 0
  @ObservationIgnored private var activeProbeCounts: [HarnessAgentKind: Int] = [:]

  init(provider: any HarnessModelProbeProvider) {
    self.provider = provider
  }

  func status(for kind: HarnessAgentKind) -> HarnessModelProbeStatus {
    statusByKind[kind] ?? .idle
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
      clearFailure(for: kind)
      return respond(
        .alreadyAvailable(
          hasLiveModels(kind) ? liveModelChoice(kind) : cachedModelChoice(source),
          efforts: effortCatalog.fetchedCandidates(for: source)))
    }
    guard !isAdapterMutating(kind) else {
      if !kindsWaitingForInstall.contains(kind) {
        statusByKind[kind] = .failed(HarnessMessages.modelProbeAdapterMutating)
      }
      return respond(.failed(HarnessMessages.modelProbeAdapterMutating))
    }
    running?.task.cancel()
    beginProbe(kind)
    statusByKind[kind] = .fetching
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
        from: target, serial: serial, startedAt: startedAt, outcome: outcome)
      return HarnessModelProbeResponse(
        source: target, result: result ?? .failed(HarnessMessages.modelProbeTerminating))
    }
    runningProbes[key] = RunningProbe(
      serial: serial, settledSource: kind == .agy ? nil : source, task: task)
    inFlight[serial] = task
    return await response(to: source, from: task)
  }

  func fetchModelsAfterInstall(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?? = nil,
    workspaceId: UUID? = nil,
    condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResult {
    guard !isTerminating, let install = installTask(kind) else {
      return await fetchModels(
        for: kind, customAdapterCommand: customAdapterCommand, workspaceId: workspaceId,
        condition: condition)
    }
    let command = customAdapterCommand ?? customAdapterCommandProvider(kind)
    kindsWaitingForInstall.insert(kind)
    statusByKind[kind] = .fetching
    let task = Task { @MainActor [weak self] () -> HarnessModelProbeResult in
      await install.value
      guard let self else { return .failed(HarnessMessages.modelProbeTerminating) }
      if self.kindsWaitingForInstall.remove(kind) != nil { self.statusByKind[kind] = .idle }
      return await self.fetchModels(
        for: kind, customAdapterCommand: .some(command), workspaceId: workspaceId,
        condition: condition)
    }
    return await waitRespectingCancellation(task)
  }

  func fetchCLIEffort(
    for kind: HarnessAgentKind,
    model: String,
    folder: String,
    customAdapterCommand: String?? = nil
  ) async -> String? {
    let candidates = effortCatalog.candidates(for: kind, model: model)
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
    let command = customAdapterCommand ?? customAdapterCommandProvider(kind)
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

  func clearFailure(for kind: HarnessAgentKind) {
    if case .failed = status(for: kind) { statusByKind[kind] = .idle }
  }

  func invalidateAdapterConfiguration(for kind: HarnessAgentKind) {
    for (key, running) in runningProbes where key.kind == kind {
      runningProbes[key] = nil
      running.task.cancel()
    }
    for query in effortQueries.values where query.kind == kind {
      query.task.cancel()
    }
    statusByKind[kind] = .idle
    effortCatalog.markUnfetched(for: kind)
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

  private func waitRespectingCancellation(
    _ task: Task<HarnessModelProbeResult, Never>
  ) async -> HarnessModelProbeResult {
    (try? await HarnessTaskWait.value(of: task)) ?? .failed(HarnessMessages.modelProbeCancelled)
  }

  private func finishProbe(
    from source: HarnessProbeSource,
    serial: UInt64,
    startedAt: ContinuousClock.Instant,
    outcome: HarnessModelProbeOutcome
  ) -> HarnessModelProbeResult {
    let kind = source.kind
    let key = ProbeKey(source)
    endProbe(kind)
    inFlight[serial] = nil
    let isCurrent = runningProbes[key]?.serial == serial
    if isCurrent { runningProbes[key] = nil }
    guard !isTerminating, !Task.isCancelled, isCurrent else {
      return .failed(HarnessMessages.modelProbeCancelled)
    }
    let current = probeSourceProvider(kind, source.customAdapterCommand, source.workspaceId)
    guard current?.hasSameTarget(as: source) == true else {
      statusByKind[kind] = .idle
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
      statusByKind[kind] = .failed(sanitized)
      return .failed(sanitized)
    }
  }

  private func finishFetched(
    from source: HarnessProbeSource,
    choice: HarnessModelChoice,
    origin: HarnessModelCacheOrigin,
    efforts: [String: HarnessEffortCandidates]
  ) -> HarnessModelProbeResult {
    let kind = source.kind
    switch commitModelCache(choice, origin, source) {
    case .saved:
      cacheRevision &+= 1
    case .preservedAuthoritative:
      break
    case .failed:
      statusByKind[kind] = .failed(HarnessMessages.modelProbeSaveFailed)
      return .failed(HarnessMessages.modelProbeSaveFailed)
    }
    statusByKind[kind] = .idle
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
    settled.agyModels = current.agyModels
    let key = ProbeKey(source)
    if runningProbes[key]?.serial == serial { runningProbes[key]?.settledSource = settled }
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
    let kind = source.kind
    return switch condition {
    case .always:
      true
    case .modelsMissing:
      !hasLiveModels(kind) && cachedModelChoice(source)?.options.isEmpty != false
    case .effortsMissing(let model):
      effortCatalog.fetchedCandidates(for: source)[model] == nil
    case .modelsOrEffortsMissing:
      needsProbe(for: source, condition: .modelsMissing)
        || effortCatalog.fetchedCandidates(for: source).isEmpty
    }
  }

  private func hasLiveModels(_ kind: HarnessAgentKind) -> Bool {
    liveModelChoice(kind)?.options.isEmpty == false
  }
}
