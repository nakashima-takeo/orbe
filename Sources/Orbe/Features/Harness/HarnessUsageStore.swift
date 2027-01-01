import Foundation
import Observation

enum HarnessAdapterInvalidationScope: Equatable, Sendable {
  case all
  case installation
  case workspace(UUID, affectsFront: Bool, previousCommand: String? = nil)
}

@MainActor
@Observable
final class HarnessUsageStore {
  typealias RefreshTask = Task<HarnessCLIQuota?, Never>

  struct RefreshKey: Hashable {
    let kind: HarnessAgentKind
    let agyCommand: String?
    var cwd: String?
  }

  private(set) var quotasByKind: [HarnessAgentKind: HarnessCLIQuota]
  private(set) var isTerminating = false

  @ObservationIgnored
  var customAdapterCommandProvider: @MainActor (HarnessAgentKind) -> String? = { _ in nil }
  @ObservationIgnored
  var agyAdapterCommandProvider: @MainActor (String?) -> HarnessAdapterCommand? = { _ in nil }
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
  var currentRefresh: [RefreshKey: RunningRefresh] = [:]
  @ObservationIgnored var inFlight: [UInt64: RefreshTask] = [:]
  @ObservationIgnored private var nextSerial: UInt64 = 0
  @ObservationIgnored private var activeProbeCounts: [HarnessAgentKind: Int] = [:]
  @ObservationIgnored var schedules: [HarnessAgentKind: Schedule] = [:]
  @ObservationIgnored private var globalConfigGeneration: [HarnessAgentKind: UInt64] = [:]
  @ObservationIgnored private var workspaceConfigGeneration: [HarnessAgentKind: [UUID: UInt64]] =
    [:]
  @ObservationIgnored var agyAttempts: [AgyTarget: TimeInterval] = [:]
  var agyUsageByTarget: [AgyTarget: AgyUsage] = [:]
  @ObservationIgnored var latestAgyVerification: [AgyVerificationKey: RefreshOperation] = [:]
  @ObservationIgnored var onPolicyChange: (@MainActor (RefreshKey, Bool) -> Void)?
  @ObservationIgnored private var changeObservers: [UUID: (HarnessAgentKind) -> Void] = [:]

  init(provider: any HarnessUsageProvider, configuration: Configuration = .default) {
    self.provider = provider
    self.configuration = configuration
    var initial: [HarnessAgentKind: HarnessCLIQuota] = [:]
    for kind in HarnessAgentKind.allCases {
      initial[kind] = .idle(kind)
    }
    self.quotasByKind = initial
  }

  func quota(for kind: HarnessAgentKind) -> HarnessCLIQuota {
    quotasByKind[kind] ?? .idle(kind)
  }

  var isAnyRefreshing: Bool {
    quotasByKind.values.contains(where: \.isRefreshing)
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

  func handleSignal(_ signal: HarnessUsageSignal) {
    guard !isTerminating else { return }
    switch signal {
    case .agyRetrySucceeded(let retry):
      clearManualLimit(retry)
    case .quotaStatusUpdated(let kind, let status, let adapter):
      applyACPQuotaStatus(status, for: kind, adapter: adapter)
    case .claudeRateLimitReceived(let rateLimit):
      applyClaudeRateLimitPatch(rateLimit)
    case .quotaCapableSessionConnected(let kind):
      enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: configuration.failedRetryCooldown))
    case .turnCompleted(let kind, let isRoot):
      switch kind {
      case .claude, .codex:
        enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: configuration.turnEndLiveCooldown))
      case .agy:
        guard isRoot else { return }
        enqueueRefresh(
          kind: .agy,
          policy: .standaloneCooldowned(cooldown: configuration.turnEndStandaloneCooldown))
      }
    case .quotaExceeded(let kind, let model, let sessionModelHints, let detail, let agyAdapter):
      guard
        !applyRuntimeQuotaExceeded(
          kind: kind, model: model, hints: sessionModelHints ?? modelHintsProvider(),
          detail: detail, agyAdapterCommand: agyAdapter)
      else { return }
      enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: 0))
    }
  }

  @discardableResult
  func refresh(
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases,
    force: Bool = true,
    isManual: Bool = false,
    customAdapterCommands: [HarnessAgentKind: String?] = [:], workspaceId: UUID? = nil,
    connectedAgy: HarnessAdapterCommand? = nil
  ) -> Task<Void, Never> {
    let tasks = kinds.compactMap {
      enqueueRefresh(
        kind: $0, policy: force ? .forced : .staleAuto, isManual: isManual,
        customAdapterCommand: customAdapterCommands[$0],
        workspaceId: $0 == .agy ? workspaceId : nil,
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

  @discardableResult
  private func enqueueRefresh(
    kind: HarnessAgentKind,
    policy: RefreshPolicy,
    isManual: Bool = false,
    customAdapterCommand: String?? = nil, workspaceId: UUID? = nil,
    connectedAgy: HarnessAdapterCommand? = nil
  ) -> RunningRefresh? {
    guard !isTerminating, !isManual || !Task.isCancelled else { return nil }
    let command =
      connectedAgy.map(\.customAdapterCommand) ?? customAdapterCommand
      ?? customAdapterCommandProvider(kind)
    let key = RefreshKey(
      kind: kind, agyCommand: kind == .agy ? command : nil, cwd: connectedAgy?.agyLaunch?.cwd)
    let agyAdapterCommand =
      connectedAgy ?? (kind == .agy ? agyAdapterCommandProvider(command) : nil)
    if let running = currentRefresh[key],
      running.agyAdapterCommand.hasSameTarget(as: agyAdapterCommand)
    {
      running.join(isManual: isManual, workspaceId: workspaceId)
      return running
    }
    let shouldRefresh = shouldAttempt(key, policy: policy, adapterCommand: agyAdapterCommand)
    let connection = shouldRefresh && kind != .agy ? liveQuotaConnection(kind) : nil
    guard shouldRefresh, connection != nil || kind == .claude || !isAdapterMutating(kind) else {
      if isManual { onPolicyChange?(key, true) }
      return nil
    }
    if connection == nil {
      if case .liveOnly = policy { return nil }
      if kind == .claude {
        settleDisconnectedClaude(isManual: isManual)
        return nil
      }
      beginProbe(kind)
    }
    let superseded = detachRefresh(key)
    let serial = beginRefreshing(key, adapterCommand: agyAdapterCommand, isManual: isManual)
    let task = RefreshTask { @MainActor [weak self] in
      await self?.run(
        key: key, policy: policy, serial: serial, connection: connection,
        source: connectedAgy.map(StandaloneSource.connected) ?? .configured(command))
    }
    let operation = RefreshOperation(serial: serial, task: task)
    let running: RunningRefresh
    if let superseded, superseded.hasRequesters {
      running = superseded
      running.operation = operation
      running.agyAdapterCommand = agyAdapterCommand
    } else {
      running = RunningRefresh(operation: operation, agyAdapterCommand: agyAdapterCommand)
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
    _ key: RefreshKey, adapterCommand: HarnessAdapterCommand?, isManual: Bool = false
  ) -> UInt64 {
    let kind = key.kind
    let current = quota(for: kind)
    let state: HarnessQuotaLoadState =
      current.state == .idle || current.state == .unavailable ? .loading : current.state
    store(
      current, state: state, pools: current.pools, updatedAt: current.updatedAt,
      overage: current.overage, isRefreshing: true, isManual: isManual)
    let uptime = monotonicNow()
    if kind == .agy {
      agyAttempts = agyAttempts.filter {
        uptime - $0.value < configuration.turnEndStandaloneCooldown
      }
      agyAttempts[AgyTarget(command: key.agyCommand, adapter: adapterCommand)] = uptime
    } else {
      schedules[kind, default: Schedule()].attempted = uptime
    }
    return issueSerial()
  }

  func issueSerial() -> UInt64 {
    nextSerial &+= 1
    return nextSerial
  }

  func finishRefreshingIfIdle(_ kind: HarnessAgentKind) {
    guard !isTerminating, !currentRefresh.keys.contains(where: { $0.kind == kind }),
      kind != .agy || !latestAgyVerification.values.contains(where: { inFlight[$0.serial] != nil })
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
    let next = HarnessCLIQuota(
      kind: current.kind,
      state: state,
      pools: pools,
      updatedAt: updatedAt,
      isRefreshing: isRefreshing ?? current.isRefreshing,
      overage: overage, isPartial: isPartial ?? current.isPartial
    )
    if next != current { quotasByKind[current.kind] = next }
    let changed = state != current.state || pools != current.pools || overage != current.overage
    let startsRefresh = isRefreshing == true
    if current.kind != .agy, isManual ? !startsRefresh : changed {
      onPolicyChange?(RefreshKey(kind: current.kind, agyCommand: nil), isManual)
    }
    if changed {
      for handler in Array(changeObservers.values) { handler(current.kind) }
    }
  }
}

extension HarnessUsageStore {
  func probeSource(
    for kind: HarnessAgentKind, workspaceId: UUID?, customAdapterCommand: String?
  ) -> HarnessProbeSource {
    HarnessProbeSource(
      kind: kind, workspaceId: workspaceId, customAdapterCommand: customAdapterCommand,
      globalGeneration: globalConfigGeneration[kind, default: 0],
      workspaceGeneration: workspaceId.flatMap { workspaceConfigGeneration[kind]?[$0] } ?? 0)
  }

  func invalidateAdapterConfiguration(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all
  ) {
    switch scope {
    case .all, .installation:
      globalConfigGeneration[kind, default: 0] &+= 1
      if kind == .agy {
        cancelAgyVerifications(matchingWorkspace: nil)
        agyAttempts.removeAll()
      }
      cancelRefreshes(for: kind)
    case .workspace(let id, let affectsFront, let previousCommand):
      workspaceConfigGeneration[kind, default: [:]][id, default: 0] &+= 1
      if kind == .agy {
        let key = RefreshKey(kind: kind, agyCommand: previousCommand)
        currentRefresh[key]?.requestingWorkspaces.remove(id)
        cancelAgyVerifications(matchingWorkspace: id)
        guard affectsFront else { return }
        if previousCommand != customAdapterCommandProvider(kind),
          currentRefresh[key]?.hasRequesters == false
        {
          detachRefresh(key)
          finishRefreshingIfIdle(kind)
        }
      } else {
        guard affectsFront else { return }
        cancelRefreshes(for: kind)
      }
    }
    schedules[kind] = nil
    guard !isTerminating, !isAdapterMutating(kind) else { return }
    refresh(kinds: [kind], force: true)
  }

  private func cancelRefreshes(for kind: HarnessAgentKind) {
    for (key, running) in currentRefresh where key.kind == kind {
      currentRefresh[key] = nil
      running.operation.task.cancel()
    }
    finishRefreshingIfIdle(kind)
  }

  func markTerminating() {
    guard !isTerminating else { return }
    isTerminating = true
    for kind in HarnessAgentKind.allCases {
      globalConfigGeneration[kind, default: 0] &+= 1
    }
    currentRefresh.removeAll()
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
