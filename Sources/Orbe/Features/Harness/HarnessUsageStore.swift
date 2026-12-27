import Foundation
import Observation

@MainActor
@Observable
final class HarnessUsageStore {
  enum Route {
    case live(HarnessACPConnection)
    case standalone(customAdapterCommand: String?)
  }

  struct RunningRefresh {
    let serial: UInt64
    let task: Task<Void, Never>
    var isManual = false
  }

  private(set) var quotasByKind: [HarnessAgentKind: HarnessCLIQuota]
  private(set) var isTerminating = false

  @ObservationIgnored
  var customAdapterCommandProvider: @MainActor (HarnessAgentKind) -> String? = { _ in nil }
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
  @ObservationIgnored var currentRefresh: [HarnessAgentKind: RunningRefresh] = [:]
  @ObservationIgnored var inFlight: [UInt64: Task<Void, Never>] = [:]
  @ObservationIgnored private var nextSerial: UInt64 = 0
  @ObservationIgnored private var activeProbeCounts: [HarnessAgentKind: Int] = [:]
  @ObservationIgnored var schedule: Schedule
  @ObservationIgnored private var configGeneration: [HarnessAgentKind: UInt64] = [:]
  @ObservationIgnored private var latestAgyVerification: (serial: UInt64, succeeded: Bool?)?
  @ObservationIgnored var onPolicyChange: (@MainActor (HarnessAgentKind, Bool) -> Void)?
  @ObservationIgnored private var changeObservers: [UUID: (HarnessAgentKind) -> Void] = [:]

  init(provider: any HarnessUsageProvider, configuration: Configuration = .default) {
    self.provider = provider
    self.configuration = configuration
    self.schedule = Schedule(configuration: configuration)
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

  var hasActiveProbes: Bool {
    !activeProbeCounts.isEmpty
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    activeProbeCounts[kind] != nil
  }

  func handleSignal(_ signal: HarnessUsageSignal) {
    guard !isTerminating else { return }
    switch signal {
    case .quotaStatusUpdated(let kind, let status):
      applyACPQuotaStatus(status, for: kind)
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
    case .quotaExceeded(let kind, let model, let sessionModelHints, let detail):
      guard
        !applyRuntimeQuotaExceeded(
          kind: kind, model: model, hints: sessionModelHints ?? modelHintsProvider(),
          detail: detail)
      else { return }
      enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: 0))
    }
  }

  func verifyAgyQuotaExhaustion(forModel modelId: String?) async
    -> HarnessAgyExhaustionVerification
  {
    guard !isTerminating, !isAdapterMutating(.agy) else { return .inconclusive }
    let generation = configGeneration[.agy, default: 0]
    var running = beginAgyVerification()
    while true {
      do {
        try await HarnessTaskWait.value(of: running.task)
      } catch {
        return .inconclusive
      }
      guard !isTerminating, !Task.isCancelled, configGeneration[.agy, default: 0] == generation,
        let latest = latestAgyVerification
      else { return .inconclusive }
      if latest.serial == running.serial || latest.succeeded != nil { break }
      guard let newer = currentRefresh[.agy], newer.serial == latest.serial else {
        return .inconclusive
      }
      running = newer
    }
    guard latestAgyVerification?.succeeded == true else { return .inconclusive }
    let quota = quota(for: .agy)
    guard quota.state == .loaded else { return .inconclusive }
    let summary = quota.exhaustionSummary(
      forModel: modelId, hints: modelHintsProvider(), at: now())
    guard summary.isExhausted else { return .notExhausted }
    return .exhausted(poolId: summary.exhaustedPools.first?.id, resetsAt: summary.recoveryAt)
  }

  @discardableResult
  func refresh(
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases,
    force: Bool = true,
    isManual: Bool = false,
    customAdapterCommands: [HarnessAgentKind: String?] = [:]
  ) -> Task<Void, Never> {
    let policy: RefreshPolicy = force ? .forced : .staleAuto
    let tasks = kinds.compactMap {
      enqueueRefresh(
        kind: $0, policy: policy, isManual: isManual,
        customAdapterCommand: customAdapterCommands[$0])
    }
    return Task { @MainActor in
      for task in tasks {
        await task.value
      }
    }
  }

  @discardableResult
  func refreshIfStale(
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases,
    customAdapterCommands: [HarnessAgentKind: String?] = [:]
  ) -> Task<Void, Never>? {
    let tasks = kinds.compactMap {
      enqueueRefresh(
        kind: $0, policy: .staleAuto, customAdapterCommand: customAdapterCommands[$0])
    }
    guard !tasks.isEmpty else { return nil }
    return Task { @MainActor in
      for task in tasks {
        await task.value
      }
    }
  }

  @discardableResult
  private func enqueueRefresh(
    kind: HarnessAgentKind,
    policy: RefreshPolicy,
    isManual: Bool = false,
    customAdapterCommand: String?? = nil
  ) -> Task<Void, Never>? {
    guard !isTerminating, !isManual || !Task.isCancelled else { return nil }
    if let running = currentRefresh[kind] {
      if isManual { currentRefresh[kind]?.isManual = true }
      return running.task
    }
    let shouldRefresh = shouldAttempt(kind: kind, policy: policy)
    let connection = shouldRefresh ? liveQuotaConnection(kind) : nil
    guard shouldRefresh, connection != nil || kind == .claude || !isAdapterMutating(kind) else {
      if isManual { onPolicyChange?(kind, true) }
      return nil
    }
    let route: Route
    if let connection {
      route = .live(connection)
    } else {
      if case .liveOnly = policy { return nil }
      if kind == .claude {
        settleDisconnectedClaude(isManual: isManual)
        return nil
      }
      route = .standalone(
        customAdapterCommand: customAdapterCommand ?? customAdapterCommandProvider(kind))
      beginProbe(kind)
    }
    beginRefreshing(kind, isManual: isManual)
    schedule.recordAttempt(kind, at: monotonicNow())
    nextSerial &+= 1
    let serial = nextSerial
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.run(route: route, kind: kind, policy: policy, serial: serial)
    }
    currentRefresh[kind] = RunningRefresh(serial: serial, task: task, isManual: isManual)
    inFlight[serial] = task
    return task
  }

  private func shouldAttempt(kind: HarnessAgentKind, policy: RefreshPolicy) -> Bool {
    schedule.shouldAttempt(
      kind: kind, policy: policy, quota: quota(for: kind), uptime: monotonicNow(), now: now())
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

  private func beginAgyVerification() -> RunningRefresh {
    if let running = currentRefresh.removeValue(forKey: .agy) {
      running.task.cancel()
      finishRefreshing(.agy)
    }
    let customAdapterCommand = customAdapterCommandProvider(.agy)
    beginProbe(.agy)
    beginRefreshing(.agy)
    schedule.recordAttempt(.agy, at: monotonicNow())
    nextSerial &+= 1
    let serial = nextSerial
    latestAgyVerification = (serial, nil)
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.runAgyVerification(serial: serial, customAdapterCommand: customAdapterCommand)
    }
    let running = RunningRefresh(serial: serial, task: task)
    currentRefresh[.agy] = running
    inFlight[serial] = task
    return running
  }

  private func runAgyVerification(serial: UInt64, customAdapterCommand: String?) async {
    defer {
      inFlight[serial] = nil
      if currentRefresh[.agy]?.serial == serial {
        currentRefresh[.agy] = nil
        if !isTerminating { finishRefreshing(.agy) }
      }
    }
    let succeeded = await runStandalone(kind: .agy, customAdapterCommand: customAdapterCommand)
    if latestAgyVerification?.serial == serial {
      latestAgyVerification = (serial, succeeded)
    }
  }

  private func beginRefreshing(_ kind: HarnessAgentKind, isManual: Bool = false) {
    let current = quota(for: kind)
    let state: HarnessQuotaLoadState =
      current.state == .idle || current.state == .unavailable ? .loading : current.state
    store(
      current, state: state, pools: current.pools, updatedAt: current.updatedAt,
      overage: current.overage, isRefreshing: true, isManual: isManual)
  }

  func finishRefreshing(_ kind: HarnessAgentKind) {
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
    isManual: Bool = false
  ) {
    let next = HarnessCLIQuota(
      kind: current.kind,
      state: state,
      pools: pools,
      updatedAt: updatedAt,
      isRefreshing: isRefreshing ?? current.isRefreshing,
      overage: overage
    )
    if next != current { quotasByKind[current.kind] = next }
    let changed = state != current.state || pools != current.pools || overage != current.overage
    let beganRefreshing = !current.isRefreshing && next.isRefreshing
    if isManual ? !beganRefreshing : changed {
      onPolicyChange?(current.kind, isManual)
    }
    if changed {
      for handler in Array(changeObservers.values) { handler(current.kind) }
    }
  }
}

extension HarnessUsageStore {
  func invalidateAdapterConfiguration(for kind: HarnessAgentKind) {
    configGeneration[kind, default: 0] &+= 1
    schedule.reset(kind)
    if let running = currentRefresh.removeValue(forKey: kind) {
      running.task.cancel()
      finishRefreshing(kind)
    }
    guard !isTerminating, !isAdapterMutating(kind) else { return }
    refresh(kinds: [kind], force: true)
  }

  func markTerminating() {
    guard !isTerminating else { return }
    isTerminating = true
    for kind in HarnessAgentKind.allCases {
      configGeneration[kind, default: 0] &+= 1
    }
    currentRefresh.removeAll()
    for task in inFlight.values {
      task.cancel()
    }
  }

  func cancelAllAndWait() async {
    markTerminating()
    for task in Array(inFlight.values) {
      await task.value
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
    if let running = currentRefresh.removeValue(forKey: kind) {
      running.task.cancel()
      finishRefreshing(kind)
    }
    enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: 0))
  }
}
