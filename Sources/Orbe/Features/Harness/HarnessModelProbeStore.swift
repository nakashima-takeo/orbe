import Foundation
import Observation

enum HarnessModelProbeStatus: Equatable, Sendable {
  case idle
  case fetching
  case failed(String)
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

  @ObservationIgnored private let provider: any HarnessModelProbeProvider
  @ObservationIgnored private var runningProbes: [ProbeKey: RunningProbe] = [:]
  @ObservationIgnored
  private var waitingForInstall: [ProbeKey: Task<HarnessModelProbeResult, Never>] = [:]
  @ObservationIgnored private var inFlight: [UInt64: Task<HarnessModelProbeResult, Never>] = [:]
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
    force: Bool
  ) async -> HarnessModelProbeResult {
    guard !isTerminating else { return .failed(HarnessMessages.modelProbeTerminating) }
    let defaultCommand = customAdapterCommandProvider(kind)
    let resolvedCommand = customAdapterCommand ?? defaultCommand
    let key = ProbeKey(kind: kind, customAdapterCommand: resolvedCommand)
    if let running = runningProbes[key] {
      return await waitRespectingCancellation(running.task)
    }
    let live = liveModelChoice(kind).flatMap { $0.options.isEmpty ? nil : $0 }
    let cached = cachedModelChoice(kind).flatMap { $0.options.isEmpty ? nil : $0 }
    if !force, live != nil || cached != nil {
      clearFailure(for: kind)
      return .alreadyAvailable
    }
    if resolvedCommand == defaultCommand, let live {
      return finishFetched(kind: kind, choice: live, origin: .acp)
    }
    if kind == .agy, let cached, cached.isAuthoritative {
      statusByKind[kind] = .idle
      return .preservedAuthoritative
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

  func fetchModelsAfterInstall(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?? = nil,
    force: Bool
  ) async -> HarnessModelProbeResult {
    guard !isTerminating, let install = installTask(kind) else {
      return await fetchModels(for: kind, customAdapterCommand: customAdapterCommand, force: force)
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
      return await self.fetchModels(for: kind, customAdapterCommand: .some(command), force: force)
    }
    waitingForInstall[key] = task
    return await waitRespectingCancellation(task)
  }

  func clearFailure(for kind: HarnessAgentKind) {
    if case .failed = status(for: kind) { statusByKind[kind] = .idle }
  }

  func invalidateAdapterConfiguration(for kind: HarnessAgentKind) {
    for (key, running) in runningProbes where key.kind == kind {
      runningProbes[key] = nil
      running.task.cancel()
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
  }

  func cancelAllAndWait() async {
    markTerminating()
    for task in Array(inFlight.values) {
      _ = await task.value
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
    case .fetched(let choice, let origin):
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
