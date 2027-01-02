import Foundation
import Observation

enum HarnessAdapterInvalidationScope: Equatable, Sendable {
  case all
  case installation
  case workspaces(Set<UUID>, includeUnscoped: Bool, affectsFront: Bool, commands: Commands = .all)

  static func workspace(_ id: UUID, affectsFront: Bool, commands: Commands = .all) -> Self {
    .workspaces([id], includeUnscoped: false, affectsFront: affectsFront, commands: commands)
  }

  enum Commands: Equatable, Sendable {
    case all
    case matching(String?)

    func includes(_ command: String?) -> Bool {
      self == .all || self == .matching(command)
    }
  }
}

@MainActor
@Observable
final class HarnessUsageStore {
  typealias RefreshTask = Task<HarnessCLIQuota?, Never>

  var sharedQuotasByKind: [HarnessAgentKind: HarnessCLIQuota]
  private(set) var isTerminating = false

  @ObservationIgnored
  var customAdapterCommandProvider: @MainActor (HarnessAgentKind) -> String? = { _ in nil }
  @ObservationIgnored
  var agyAdapterCommandProvider: @MainActor (String?) -> HarnessAdapterCommand? = { _ in nil }
  @ObservationIgnored var settleShellPATH: @Sendable () -> Void = {}
  @ObservationIgnored
  var liveQuotaConnection: @MainActor (HarnessAgentKind) -> HarnessACPConnection? = { _ in nil }
  @ObservationIgnored
  var modelHintsProvider: @MainActor () -> HarnessQuotaModelHints = { .empty }
  @ObservationIgnored var isAdapterMutating: @MainActor (HarnessAgentKind) -> Bool = { _ in false }
  @ObservationIgnored var now: () -> Date = { Date() }
  @ObservationIgnored var monotonicNow: () -> TimeInterval = {
    ProcessInfo.processInfo.systemUptime
  }

  @ObservationIgnored let configuration: Configuration
  @ObservationIgnored let provider: any HarnessUsageProvider
  @ObservationIgnored let adapterConfiguration: HarnessAdapterConfigurationState
  var currentRefresh: [RefreshKey: RunningRefresh] = [:]
  @ObservationIgnored var inFlight: [UInt64: RefreshTask] = [:]
  @ObservationIgnored private(set) var nextSerial: UInt64 = 0
  @ObservationIgnored private var activeProbeCounts: [HarnessAgentKind: Int] = [:]
  @ObservationIgnored var schedules: [HarnessAgentKind: Schedule] = [:]
  @ObservationIgnored var agyAttempts: [AgyTarget: TimeInterval] = [:]
  var agyUsageByTarget: [AgyTarget: AgyUsage] = [:]
  var latestAgyVerification: [AgyVerificationKey: RunningAgyVerification] = [:]
  @ObservationIgnored var onPolicyChange: (@MainActor (RefreshKey, Bool) -> Void)?
  @ObservationIgnored private var changeObservers: [UUID: (HarnessAgentKind) -> Void] = [:]

  init(
    provider: any HarnessUsageProvider,
    configuration: Configuration = .default,
    adapterConfiguration: HarnessAdapterConfigurationState? = nil
  ) {
    self.provider = provider
    self.configuration = configuration
    self.adapterConfiguration = adapterConfiguration ?? HarnessAdapterConfigurationState()
    var initial: [HarnessAgentKind: HarnessCLIQuota] = [:]
    for kind in HarnessAgentKind.allCases where kind != .agy {
      initial[kind] = .idle(kind)
    }
    self.sharedQuotasByKind = initial
  }

  var quotasByKind: [HarnessAgentKind: HarnessCLIQuota] {
    var quotas = sharedQuotasByKind
    quotas[.agy] = quota(for: .agy)
    return quotas
  }

  func quota(for kind: HarnessAgentKind) -> HarnessCLIQuota {
    if kind == .agy {
      let command = customAdapterCommandProvider(.agy)
      return displayedAgyQuota(command: command, adapter: agyAdapterCommandProvider(command))
        ?? .idle(.agy)
    }
    return sharedQuotasByKind[kind] ?? .idle(kind)
  }

  var isAnyRefreshing: Bool {
    sharedQuotasByKind.values.contains(where: \.isRefreshing)
      || !currentRefresh.isEmpty || !latestAgyVerification.isEmpty
  }

  var canRefreshManually: Bool {
    !isTerminating && currentRefresh.isEmpty
  }

  var hasActiveProbes: Bool {
    !activeProbeCounts.isEmpty
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    activeProbeCounts[kind] != nil
  }

  @discardableResult
  func handleSignal(_ signal: HarnessUsageSignal) -> RuntimeQuotaRecordOutcome? {
    guard !isTerminating else { return nil }
    switch signal {
    case .agyRetrySucceeded(let retry, let completedModel):
      clearManualLimit(retry, completedModel: completedModel)
    case .quotaStatusUpdated(let kind, let status, let adapter):
      applyACPQuotaStatus(status, for: kind, adapter: adapter)
    case .claudeRateLimitReceived(let rateLimit):
      applyClaudeRateLimitPatch(rateLimit)
    case .quotaCapableSessionConnected(let kind):
      enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: configuration.failedRetryCooldown))
    case .turnCompleted(let kind, let isRoot, let agyAdapter):
      switch kind {
      case .claude, .codex:
        enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: configuration.turnEndLiveCooldown))
      case .agy:
        guard isRoot, let agyAdapter, HarnessAgyUsageCommand(adapterCommand: agyAdapter) != nil
        else { return nil }
        enqueueRefresh(
          kind: .agy,
          policy: .standaloneCooldowned(cooldown: configuration.turnEndStandaloneCooldown),
          connectedAgy: agyAdapter)
      }
    case .quotaExceeded(let kind, let model, let sessionModelHints, let detail, let agyAdapter):
      let outcome = applyRuntimeQuotaExceeded(
        kind: kind, model: model, hints: sessionModelHints ?? modelHintsProvider(),
        detail: detail, agyAdapterCommand: agyAdapter)
      if !outcome.wasRecorded {
        enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: 0))
      }
      return outcome
    }
    return nil
  }

  @discardableResult
  func refresh(
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases,
    force: Bool = true,
    isManual: Bool = false,
    customAdapterCommands: [HarnessAgentKind: String?] = [:], workspaceId: UUID? = nil,
    cwd: String? = nil,
    connectedAgy: HarnessAdapterCommand? = nil
  ) -> Task<Void, Never> {
    let tasks = kinds.compactMap {
      enqueueRefresh(
        kind: $0, policy: force ? .forced : .staleAuto, isManual: isManual,
        customAdapterCommand: customAdapterCommands[$0],
        workspaceId: $0 == .agy ? workspaceId : nil,
        cwd: $0 == .agy ? cwd : nil,
        connectedAgy: $0 == .agy ? connectedAgy : nil
      )
    }
    return waitForAll(tasks)
  }

  @discardableResult
  func refreshIfStale(
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases
  ) -> Task<Void, Never>? {
    let tasks = kinds.compactMap { enqueueRefresh(kind: $0, policy: .staleAuto) }
    return tasks.isEmpty ? nil : waitForAll(tasks)
  }

  private func waitForAll(_ tasks: [RunningRefresh]) -> Task<Void, Never> {
    Task { @MainActor in
      for task in tasks { await task.wait() }
    }
  }

  func resolvedConfiguredAgyAdapter(
    command: String?, cwd: String?
  ) -> HarnessAdapterCommand? {
    guard let adapter = agyAdapterCommandProvider(command) else { return nil }
    return cwd.map { adapter.inDirectory($0) } ?? adapter
  }

  @discardableResult
  private func enqueueRefresh(
    kind: HarnessAgentKind,
    policy: RefreshPolicy,
    isManual: Bool = false,
    customAdapterCommand: String?? = nil, workspaceId: UUID? = nil,
    cwd: String? = nil,
    connectedAgy: HarnessAdapterCommand? = nil
  ) -> RunningRefresh? {
    guard !isTerminating, !isManual || !Task.isCancelled else { return nil }
    let command =
      connectedAgy.map(\.customAdapterCommand) ?? customAdapterCommand
      ?? customAdapterCommandProvider(kind)
    let agyAdapterCommand =
      connectedAgy
      ?? (kind == .agy ? resolvedConfiguredAgyAdapter(command: command, cwd: cwd) : nil)
    let key = RefreshKey(
      kind: kind, agyCommand: kind == .agy ? command : nil, adapter: agyAdapterCommand)
    let isConnected = connectedAgy != nil
    if let running = currentRefresh[key], running.isConnected || !isConnected {
      running.join(isManual: isManual, workspaceId: workspaceId)
      return running
    }
    let shouldRefresh = shouldAttempt(key, policy: policy)
    let connection = shouldRefresh && kind != .agy ? liveQuotaConnection(kind) : nil
    guard shouldRefresh, connection != nil || kind == .claude || !isAdapterMutating(kind) else {
      if isManual { onPolicyChange?(key, true) }
      return nil
    }
    let previous = currentRefresh[key] != nil ? detachRefresh(key) : nil
    if connection == nil {
      if case .liveOnly = policy { return nil }
      if kind == .claude {
        settleDisconnectedClaude(isManual: isManual)
        return nil
      }
      beginProbe(kind)
    }
    let serial = beginRefreshing(key, isManual: isManual)
    let task = RefreshTask { @MainActor [weak self] in
      await self?.run(
        key: key, policy: policy, serial: serial, connection: connection,
        source: connectedAgy.map(StandaloneSource.connected)
          ?? .configured(command: command, cwd: cwd))
    }
    let operation = RefreshOperation(serial: serial, task: task)
    let running: RunningRefresh
    if let previous, previous.hasRequesters {
      previous.operation = operation
      previous.isConnected = isConnected
      running = previous
    } else {
      running = RunningRefresh(operation: operation, isConnected: isConnected)
    }
    running.join(isManual: isManual, workspaceId: workspaceId)
    currentRefresh[key] = running
    inFlight[serial] = task
    return running
  }

  private func settleDisconnectedClaude(isManual: Bool) {
    let current = quota(for: .claude)
    let active = current.activePools(at: now())
    if current.state == .loaded, !active.isEmpty {
      store(
        current, state: .loaded, pools: active, updatedAt: current.updatedAt,
        overage: current.overage, isManual: isManual)
      return
    }
    var overage = current.overage
    overage?.runtimeRejection = nil
    store(
      current, state: .unavailable, pools: [], updatedAt: nil, overage: overage,
      isRefreshing: false, isManual: isManual)
  }

  func beginRefreshing(
    _ key: RefreshKey, isManual: Bool = false
  ) -> UInt64 {
    let kind = key.kind
    let uptime = monotonicNow()
    if kind == .agy {
      agyAttempts = agyAttempts.filter {
        uptime - $0.value < configuration.turnEndStandaloneCooldown
      }
      agyAttempts[key.target] = uptime
    } else {
      let current = quota(for: kind)
      let state: HarnessQuotaLoadState =
        current.state == .idle || current.state == .unavailable ? .loading : current.state
      store(
        current, state: state, pools: current.pools, updatedAt: current.updatedAt,
        overage: current.overage, isRefreshing: true, isManual: isManual)
      schedules[kind, default: Schedule()].attempted = uptime
    }
    return issueSerial()
  }

  func issueSerial() -> UInt64 {
    nextSerial &+= 1
    return nextSerial
  }

  func finishRefreshingIfIdle(_ kind: HarnessAgentKind) {
    guard kind != .agy, !isTerminating, !currentRefresh.keys.contains(where: { $0.kind == kind })
    else { return }
    let current = quota(for: kind)
    let state: HarnessQuotaLoadState = current.state == .loading ? .idle : current.state
    store(
      current, state: state, pools: current.pools, updatedAt: current.updatedAt,
      overage: current.overage, isRefreshing: false
    )
  }

  func beginProbe(_ kind: HarnessAgentKind) {
    activeProbeCounts[kind, default: 0] += 1
  }

  func endProbe(_ kind: HarnessAgentKind) {
    let remaining = (activeProbeCounts[kind] ?? 1) - 1
    activeProbeCounts[kind] = remaining > 0 ? remaining : nil
  }

  func store(
    _ current: HarnessCLIQuota,
    state: HarnessQuotaLoadState,
    pools: [HarnessQuotaPool],
    updatedAt: Date?,
    overage: HarnessOverageQuota?,
    isRefreshing: Bool? = nil,
    isManual: Bool = false,
    isPartial: Bool? = nil
  ) {
    guard current.kind != .agy else { return }
    let next = HarnessCLIQuota(
      kind: current.kind,
      state: state,
      pools: pools,
      updatedAt: updatedAt,
      isRefreshing: isRefreshing ?? current.isRefreshing,
      overage: overage, isPartial: isPartial ?? current.isPartial
    )
    if next != current { sharedQuotasByKind[current.kind] = next }
    let changed = state != current.state || pools != current.pools || overage != current.overage
    let startsRefresh = isRefreshing == true
    if isManual ? !startsRefresh : changed {
      onPolicyChange?(RefreshKey(kind: current.kind, agyCommand: nil), isManual)
    }
    if changed {
      notifyChangeObservers(current.kind)
    }
  }

  func notifyChangeObservers(_ kind: HarnessAgentKind) {
    for handler in Array(changeObservers.values) { handler(kind) }
  }
}

extension HarnessUsageStore {
  func markTerminating(advancesConfigurationGeneration: Bool = true) {
    guard !isTerminating else { return }
    isTerminating = true
    if advancesConfigurationGeneration {
      adapterConfiguration.invalidateAll()
    }
    currentRefresh.removeAll()
    for running in latestAgyVerification.values {
      running.isCancelled = true
    }
    latestAgyVerification.removeAll()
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

  func addChangeObserver(_ handler: @escaping (HarnessAgentKind) -> Void) -> UUID {
    let id = UUID()
    changeObservers[id] = handler
    return id
  }

  func removeChangeObserver(_ id: UUID) {
    changeObservers.removeValue(forKey: id)
  }

  func forceLiveRefreshAfterRuntimeRejection(_ kind: HarnessAgentKind) {
    cancelRefreshes(for: kind)
    enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: 0))
  }
}
