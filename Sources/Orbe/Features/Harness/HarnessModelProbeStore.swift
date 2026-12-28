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
}

enum HarnessModelProbeResult: Equatable, Sendable {
  case fetched(HarnessModelChoice)
  case alreadyAvailable
  case preservedAuthoritative
  case failed(String)
}

@MainActor
@Observable
final class HarnessModelProbeStore {
  private struct ProbeKey: Hashable {
    let kind: HarnessAgentKind
    let customAdapterCommand: String?
  }

  private struct RunningProbe {
    let serial: UInt64
    let task: Task<HarnessModelProbeResult, Never>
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
  @ObservationIgnored var isAdapterMutating: @MainActor (HarnessAgentKind) -> Bool = { _ in false }
  @ObservationIgnored
  var installTask: @MainActor (HarnessAgentKind) -> Task<Void, Never>? = { _ in nil }
  @ObservationIgnored
  var liveModelChoice: @MainActor (HarnessAgentKind) -> HarnessModelChoice? = { _ in nil }
  @ObservationIgnored
  var cachedModelChoice: @MainActor (HarnessAgentKind) -> HarnessModelChoice? = { _ in nil }
  @ObservationIgnored
  var commitModelCache:
    @MainActor (HarnessAgentKind, HarnessModelChoice, HarnessModelCacheOrigin) ->
      HarnessModelCacheCommitResult = { _, _, _ in .failed }

  @ObservationIgnored var effortCatalog = HarnessEffortCatalog()
  @ObservationIgnored var canLaunchCLI: @MainActor (_ folder: String) -> Bool = { _ in false }

  @ObservationIgnored private let provider: any HarnessModelProbeProvider
  @ObservationIgnored private var runningProbes: [ProbeKey: RunningProbe] = [:]
  @ObservationIgnored
  private var waitingForInstall: [ProbeKey: Task<HarnessModelProbeResult, Never>] = [:]
  @ObservationIgnored private var inFlight: [UInt64: Task<HarnessModelProbeResult, Never>] = [:]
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
    condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResult {
    guard !isTerminating else { return .failed(HarnessMessages.modelProbeTerminating) }
    let defaultCommand = customAdapterCommandProvider(kind)
    let resolvedCommand = customAdapterCommand ?? defaultCommand
    let key = ProbeKey(kind: kind, customAdapterCommand: resolvedCommand)
    if let running = runningProbes[key] {
      return await waitRespectingCancellation(running.task)
    }
    if let known = resultWithoutProbe(
      for: kind, condition: condition, usesDefaultCommand: resolvedCommand == defaultCommand)
    {
      return known
    }
    guard !isAdapterMutating(kind) else {
      if !waitingForInstall.keys.contains(where: { $0.kind == kind }) {
        statusByKind[kind] = .failed(HarnessMessages.modelProbeAdapterMutating)
      }
      return .failed(HarnessMessages.modelProbeAdapterMutating)
    }
    beginProbe(kind)
    statusByKind[kind] = .fetching
    nextSerial &+= 1
    let serial = nextSerial
    let provider = self.provider
    let task = Task { @MainActor [weak self] () -> HarnessModelProbeResult in
      let outcome = await provider.fetchModels(for: kind, customAdapterCommand: resolvedCommand)
      guard let self else { return .failed(HarnessMessages.modelProbeTerminating) }
      return self.finishProbe(kind: kind, key: key, serial: serial, outcome: outcome)
    }
    runningProbes[key] = RunningProbe(serial: serial, task: task)
    inFlight[serial] = task
    return await waitRespectingCancellation(task)
  }

  private func resultWithoutProbe(
    for kind: HarnessAgentKind, condition: HarnessModelProbeCondition, usesDefaultCommand: Bool
  ) -> HarnessModelProbeResult? {
    let live = liveModelChoice(kind).flatMap { $0.options.isEmpty ? nil : $0 }
    let cached = cachedModelChoice(kind).flatMap { $0.options.isEmpty ? nil : $0 }
    switch condition {
    case .effortsMissing(let model):
      guard effortCatalog.candidates(for: kind, model: model)?.isFetched == true else {
        return nil
      }
      clearFailure(for: kind)
      return .alreadyAvailable
    case .modelsMissing where live != nil || cached != nil:
      clearFailure(for: kind)
      return .alreadyAvailable
    case .always, .modelsMissing:
      if usesDefaultCommand, let live {
        return finishFetched(kind: kind, choice: live, origin: .acp)
      }
      if kind == .agy, let cached, cached.isAuthoritative {
        statusByKind[kind] = .idle
        return .preservedAuthoritative
      }
      return nil
    }
  }

  func fetchModelsAfterInstall(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?? = nil,
    condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResult {
    guard !isTerminating, let install = installTask(kind) else {
      return await fetchModels(
        for: kind, customAdapterCommand: customAdapterCommand, condition: condition)
    }
    let command = customAdapterCommand ?? customAdapterCommandProvider(kind)
    let key = ProbeKey(kind: kind, customAdapterCommand: command)
    if let waiting = waitingForInstall[key] {
      return await waitRespectingCancellation(waiting)
    }
    statusByKind[kind] = .fetching
    let task = Task { @MainActor [weak self] () -> HarnessModelProbeResult in
      await install.value
      guard let self else { return .failed(HarnessMessages.modelProbeTerminating) }
      self.waitingForInstall[key] = nil
      self.statusByKind[kind] = .idle
      return await self.fetchModels(
        for: kind, customAdapterCommand: .some(command), condition: condition)
    }
    waitingForInstall[key] = task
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
      let value = await provider.fetchCLIEffort(query, customAdapterCommand: command)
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
    kind: HarnessAgentKind,
    key: ProbeKey,
    serial: UInt64,
    outcome: HarnessModelProbeOutcome
  ) -> HarnessModelProbeResult {
    endProbe(kind)
    inFlight[serial] = nil
    let isCurrent = runningProbes[key]?.serial == serial
    if isCurrent { runningProbes[key] = nil }
    guard !isTerminating, !Task.isCancelled, isCurrent else {
      return .failed(HarnessMessages.modelProbeCancelled)
    }
    switch outcome {
    case .fetched(let choice, let origin, let efforts):
      effortCatalog.recordFetched(efforts, for: kind)
      return finishFetched(kind: kind, choice: choice, origin: origin)
    case .unavailable(let message), .failed(let message):
      let sanitized = HarnessTextSanitizer.sanitizeErrorMessage(
        message, fallback: HarnessMessages.modelProbeInvalidResponse)
      statusByKind[kind] = .failed(sanitized)
      return .failed(sanitized)
    }
  }

  private func finishFetched(
    kind: HarnessAgentKind,
    choice: HarnessModelChoice,
    origin: HarnessModelCacheOrigin
  ) -> HarnessModelProbeResult {
    switch commitModelCache(kind, choice, origin) {
    case .saved:
      statusByKind[kind] = .idle
      cacheRevision &+= 1
      return .fetched(choice)
    case .preservedAuthoritative:
      statusByKind[kind] = .idle
      return .preservedAuthoritative
    case .failed:
      statusByKind[kind] = .failed(HarnessMessages.modelProbeSaveFailed)
      return .failed(HarnessMessages.modelProbeSaveFailed)
    }
  }

  private func beginProbe(_ kind: HarnessAgentKind) {
    activeProbeCounts[kind, default: 0] += 1
  }

  private func endProbe(_ kind: HarnessAgentKind) {
    let remaining = (activeProbeCounts[kind] ?? 1) - 1
    activeProbeCounts[kind] = remaining > 0 ? remaining : nil
  }
}
