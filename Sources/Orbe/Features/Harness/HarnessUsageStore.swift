import Foundation
import Observation

/// 3 CLI のプラン使用量をアプリ全体で 1 つ保持し、取得経路の選択・更新間隔・重複実行・取消・終了回収を調停する。
/// 実 I/O の要否は非同期タスクを起こす前に同期で裁定し、不要な `.loading` 遷移を起こさない。
@MainActor
@Observable
final class HarnessUsageStore {
  private enum Route {
    case live(HarnessACPConnection)
    case standalone(customAdapterCommand: String?)
  }

  private struct RunningRefresh {
    let serial: UInt64
    let task: Task<Void, Never>
  }

  private(set) var quotasByKind: [HarnessAgentKind: HarnessCLIQuota]
  private(set) var isTerminating = false

  @ObservationIgnored
  var customAdapterCommandProvider: @MainActor (HarnessAgentKind) -> String? = { _ in nil }
  @ObservationIgnored
  var liveQuotaConnection: @MainActor (HarnessAgentKind) -> HarnessACPConnection? = { _ in nil }
  @ObservationIgnored var isAdapterMutating: @MainActor (HarnessAgentKind) -> Bool = { _ in false }
  @ObservationIgnored var now: () -> Date = { Date() }
  @ObservationIgnored var monotonicNow: () -> TimeInterval = {
    ProcessInfo.processInfo.systemUptime
  }

  @ObservationIgnored let configuration: Configuration
  @ObservationIgnored private let provider: any HarnessUsageProvider
  @ObservationIgnored private var currentRefresh: [HarnessAgentKind: RunningRefresh] = [:]
  @ObservationIgnored private var inFlight: [UInt64: Task<Void, Never>] = [:]
  @ObservationIgnored private var nextSerial: UInt64 = 0
  @ObservationIgnored private var activeProbeCounts: [HarnessAgentKind: Int] = [:]
  @ObservationIgnored private var schedule: Schedule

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

  /// 未接続時取得のプロセスが起動中か（アプリ終了時の回収待ち判定）。
  var hasActiveProbes: Bool {
    !activeProbeCounts.isEmpty
  }

  /// 指定 CLI のアダプタを未接続時取得で使用中か（アダプタ管理の旧世代回収・削除の排他判定）。
  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    activeProbeCounts[kind] != nil
  }

  // MARK: - 受信・更新口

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
    }
  }

  @discardableResult
  func refresh(
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases,
    force: Bool = true
  ) -> Task<Void, Never> {
    let policy: RefreshPolicy = force ? .manualForce : .staleAuto
    let tasks = kinds.compactMap { enqueueRefresh(kind: $0, policy: policy) }
    return Task { @MainActor in
      for task in tasks {
        await task.value
      }
    }
  }

  @discardableResult
  func refreshIfStale(
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases
  ) -> Task<Void, Never>? {
    let tasks = kinds.compactMap { enqueueRefresh(kind: $0, policy: .staleAuto) }
    guard !tasks.isEmpty else { return nil }
    return Task { @MainActor in
      for task in tasks {
        await task.value
      }
    }
  }

  /// アダプタの導入・更新・削除・カスタムコマンド変更の後に、間隔判定を解いて進行中の取得を取り消し、再評価する。
  func invalidateAdapterConfiguration(for kind: HarnessAgentKind) {
    schedule.reset(kind)
    if let running = currentRefresh.removeValue(forKey: kind) {
      running.task.cancel()
      finishRefreshing(kind)
    }
    guard !isTerminating, !isAdapterMutating(kind) else { return }
    refresh(kinds: [kind], force: true)
  }

  // MARK: - 終了

  func markTerminating() {
    guard !isTerminating else { return }
    isTerminating = true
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

  // MARK: - 同期前処理

  @discardableResult
  private func enqueueRefresh(kind: HarnessAgentKind, policy: RefreshPolicy) -> Task<Void, Never>? {
    guard !isTerminating else { return nil }
    if let running = currentRefresh[kind] { return running.task }
    guard shouldAttempt(kind: kind, policy: policy) else { return nil }
    let route: Route
    if let conn = liveQuotaConnection(kind) {
      route = .live(conn)
    } else {
      if case .liveOnly = policy { return nil }
      if kind == .claude {
        settleDisconnectedClaude()
        return nil
      }
      guard !isAdapterMutating(kind) else { return nil }
      route = .standalone(customAdapterCommand: customAdapterCommandProvider(kind))
      beginProbe(kind)
    }
    beginRefreshing(kind)
    schedule.recordAttempt(kind, at: monotonicNow())
    nextSerial &+= 1
    let serial = nextSerial
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.run(route: route, kind: kind, policy: policy, serial: serial)
    }
    currentRefresh[kind] = RunningRefresh(serial: serial, task: task)
    inFlight[serial] = task
    return task
  }

  private func shouldAttempt(kind: HarnessAgentKind, policy: RefreshPolicy) -> Bool {
    schedule.shouldAttempt(
      kind: kind, policy: policy, quota: quota(for: kind), uptime: monotonicNow(), now: now())
  }

  /// 未接続の `claude` は裏で取得しないため、キャッシュの失効整理だけを同期で完結させる。
  private func settleDisconnectedClaude() {
    let current = quota(for: .claude)
    let active = current.activePools(at: now())
    if current.state == .loaded, !active.isEmpty {
      if active != current.pools {
        store(current, state: .loaded, pools: active, updatedAt: current.updatedAt)
      }
      return
    }
    store(current, state: .unavailable, pools: [], updatedAt: nil, isRefreshing: false)
    schedule.recordConfirmed(.claude, updated: false, at: monotonicNow())
  }

  private func beginRefreshing(_ kind: HarnessAgentKind) {
    let current = quota(for: kind)
    let state: HarnessQuotaLoadState =
      current.state == .idle || current.state == .unavailable ? .loading : current.state
    store(
      current, state: state, pools: current.pools, updatedAt: current.updatedAt, isRefreshing: true)
  }

  private func finishRefreshing(_ kind: HarnessAgentKind) {
    let current = quota(for: kind)
    let state: HarnessQuotaLoadState = current.state == .loading ? .idle : current.state
    store(
      current, state: state, pools: current.pools, updatedAt: current.updatedAt, isRefreshing: false
    )
  }

  private func beginProbe(_ kind: HarnessAgentKind) {
    activeProbeCounts[kind, default: 0] += 1
  }

  private func endProbe(_ kind: HarnessAgentKind) {
    let remaining = (activeProbeCounts[kind] ?? 1) - 1
    activeProbeCounts[kind] = remaining > 0 ? remaining : nil
  }

  // MARK: - 非同期実行と結果適用

  private func run(route: Route, kind: HarnessAgentKind, policy: RefreshPolicy, serial: UInt64)
    async
  {
    defer {
      inFlight[serial] = nil
      if currentRefresh[kind]?.serial == serial {
        currentRefresh[kind] = nil
        if !isTerminating { finishRefreshing(kind) }
      }
    }
    switch route {
    case .live(let conn):
      let result = await Self.fetchLiveQuota(conn, timeout: configuration.liveQuotaTimeout)
      guard isCurrent(serial, kind: kind) else { return }
      switch result {
      case .success(let status):
        applyACPQuotaStatus(status, for: kind)
      case .failure(let error):
        guard canFallBackToStandalone(kind: kind, policy: policy, error: error) else {
          recordFailedRefresh(for: kind)
          return
        }
        beginProbe(kind)
        await runStandalone(kind: kind, customAdapterCommand: customAdapterCommandProvider(kind))
      }
    case .standalone(let customAdapterCommand):
      await runStandalone(kind: kind, customAdapterCommand: customAdapterCommand)
    }
  }

  /// `beginProbe` 済みの未接続時取得を 1 回実行し、取り消されていなければ結果を適用する。
  private func runStandalone(kind: HarnessAgentKind, customAdapterCommand: String?) async {
    let outcome = await provider.fetchStandaloneQuota(
      for: kind, customAdapterCommand: customAdapterCommand)
    endProbe(kind)
    guard !Task.isCancelled, !isTerminating else { return }
    switch outcome {
    case .loaded(let pools):
      let current = quota(for: kind)
      store(current, state: .loaded, pools: pools, updatedAt: now())
      schedule.recordConfirmed(kind, updated: true, at: monotonicNow())
    case .unavailable:
      store(quota(for: kind), state: .unavailable, pools: [], updatedAt: nil)
      schedule.recordConfirmed(kind, updated: false, at: monotonicNow())
    case .failed:
      recordFailedRefresh(for: kind)
    }
  }

  private func canFallBackToStandalone(
    kind: HarnessAgentKind,
    policy: RefreshPolicy,
    error: Error
  ) -> Bool {
    guard kind == .codex, policy == .manualForce || policy == .staleAuto,
      !Task.isCancelled, !isTerminating, !isAdapterMutating(kind)
    else { return false }
    switch error {
    case HarnessACPError.connectionClosed, HarnessACPError.processExited:
      return true
    default:
      return false
    }
  }

  private func isCurrent(_ serial: UInt64, kind: HarnessAgentKind) -> Bool {
    !isTerminating && !Task.isCancelled && currentRefresh[kind]?.serial == serial
  }

  private func applyACPQuotaStatus(_ status: HarnessACPQuotaStatus, for kind: HarnessAgentKind) {
    let pools = HarnessQuotaPool.from(acpStatus: status, kind: kind)
    let current = quota(for: kind)
    if pools.isEmpty {
      store(current, state: .unavailable, pools: [], updatedAt: nil)
    } else {
      store(current, state: .loaded, pools: pools, updatedAt: now())
    }
    schedule.recordConfirmed(kind, updated: !pools.isEmpty, at: monotonicNow())
  }

  private func applyClaudeRateLimitPatch(_ rateLimit: HarnessACPClaudeRateLimit) {
    let current = quota(for: .claude)
    let base = current.state == .loaded ? current.pools : []
    guard let pools = HarnessQuotaPool.applyingClaudeRateLimit(rateLimit, to: base) else { return }
    store(current, state: .loaded, pools: pools, updatedAt: now())
    schedule.recordUpdated(.claude, at: monotonicNow())
  }

  private func recordFailedRefresh(for kind: HarnessAgentKind) {
    let current = quota(for: kind)
    if current.state != .loaded {
      store(current, state: .unavailable, pools: [], updatedAt: nil)
    }
    schedule.recordFailed(kind, at: monotonicNow())
  }

  private func store(
    _ current: HarnessCLIQuota,
    state: HarnessQuotaLoadState,
    pools: [HarnessQuotaPool],
    updatedAt: Date?,
    isRefreshing: Bool? = nil
  ) {
    let next = HarnessCLIQuota(
      kind: current.kind,
      state: state,
      pools: pools,
      updatedAt: updatedAt,
      isRefreshing: isRefreshing ?? current.isRefreshing
    )
    if next != current { quotasByKind[current.kind] = next }
  }
}
