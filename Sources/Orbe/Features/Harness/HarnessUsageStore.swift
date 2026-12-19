import Foundation
import Observation

/// 3 CLI のプラン使用量をアプリ全体で 1 つ保持し、取得経路の選択・更新間隔・重複実行・取消・終了回収を調停する。
/// 実 I/O の要否は非同期タスクを起こす前に同期で裁定し、不要な `.loading` 遷移を起こさない。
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
  @ObservationIgnored let provider: any HarnessUsageProvider
  @ObservationIgnored var currentRefresh: [HarnessAgentKind: RunningRefresh] = [:]
  @ObservationIgnored var inFlight: [UInt64: Task<Void, Never>] = [:]
  @ObservationIgnored private var nextSerial: UInt64 = 0
  @ObservationIgnored private var activeProbeCounts: [HarnessAgentKind: Int] = [:]
  @ObservationIgnored var schedule: Schedule
  /// 構成変更・終了で進む世代。`await` を挟む裏取りが古い構成の結果を返さないようにする。
  @ObservationIgnored private var configGeneration: [HarnessAgentKind: UInt64] = [:]
  /// 最後に始めた `agy` 裏取りの通番と、完了済みならその成否。
  @ObservationIgnored private var latestAgyVerification: (serial: UInt64, succeeded: Bool?)?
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
    case .quotaExceeded(let kind, let model, let detail):
      guard !applyRuntimeQuotaExceeded(kind: kind, model: model, detail: detail) else { return }
      enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: 0))
    }
  }

  /// `agy` の警告文言を受けたターンについて、進行中の取得へ合流せず `agy usage --json` を取り直し、
  /// 指定モデルに効く枠の上限到達を判定する。後から別の裏取りが始まればその結果で判定する。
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
    let summary = quota.exhaustionSummary(forModel: modelId, at: now())
    guard summary.isExhausted else { return .notExhausted }
    return .exhausted(poolId: summary.exhaustedPools.first?.id, resetsAt: summary.recoveryAt)
  }

  /// `customAdapterCommands` に含まれる CLI は未接続時取得でそのカスタムコマンドを使い、含まれない CLI は
  /// 前面 workspace のカスタムコマンドを使う。
  @discardableResult
  func refresh(
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases,
    force: Bool = true,
    customAdapterCommands: [HarnessAgentKind: String?] = [:]
  ) -> Task<Void, Never> {
    let policy: RefreshPolicy = force ? .manualForce : .staleAuto
    let tasks = kinds.compactMap {
      enqueueRefresh(kind: $0, policy: policy, customAdapterCommand: customAdapterCommands[$0])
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

  /// アダプタの導入・更新・削除・カスタムコマンド変更の後に、間隔判定を解いて進行中の取得を取り消し、再評価する。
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

  // MARK: - 終了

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

  // MARK: - 同期前処理

  @discardableResult
  private func enqueueRefresh(
    kind: HarnessAgentKind,
    policy: RefreshPolicy,
    customAdapterCommand: String?? = nil
  ) -> Task<Void, Never>? {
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
      route = .standalone(
        customAdapterCommand: customAdapterCommand ?? customAdapterCommandProvider(kind))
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

  /// 未接続の `claude` は裏で取得しないため、キャッシュの失効整理だけを同期で完結させる。取得ではないので
  /// 取得時刻は記録せず、直後の接続でのライブ取得を間隔判定で止めない。未失効の定額枠が無くなれば、
  /// 従量課金枠の過渡的な証跡も消す（未接続のまま永久に利用不可と扱わない）。
  private func settleDisconnectedClaude() {
    let current = quota(for: .claude)
    let active = current.activePools(at: now())
    if current.state == .loaded, !active.isEmpty {
      if active != current.pools {
        store(
          current, state: .loaded, pools: active, updatedAt: current.updatedAt,
          overage: current.overage)
      }
      return
    }
    var overage = current.overage
    overage?.runtimeRejection = nil
    store(
      current, state: .unavailable, pools: [], updatedAt: nil, overage: overage,
      isRefreshing: false)
  }

  /// 進行中の `agy` 取得を取り消し、裏取りを新しい世代の取得として登録する（後続の更新はこれへ合流する）。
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

  private func beginRefreshing(_ kind: HarnessAgentKind) {
    let current = quota(for: kind)
    let state: HarnessQuotaLoadState =
      current.state == .idle || current.state == .unavailable ? .loading : current.state
    store(
      current, state: state, pools: current.pools, updatedAt: current.updatedAt,
      overage: current.overage, isRefreshing: true)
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
    isRefreshing: Bool? = nil
  ) {
    let next = HarnessCLIQuota(
      kind: current.kind,
      state: state,
      pools: pools,
      updatedAt: updatedAt,
      isRefreshing: isRefreshing ?? current.isRefreshing,
      overage: overage
    )
    guard next != current else { return }
    quotasByKind[current.kind] = next
    notifyContentChange(from: current, to: next)
  }
}

extension HarnessUsageStore {
  /// 利用枠の中身（状態・定額枠・従量課金枠）が変わったときだけ呼ぶ（取得中フラグだけの変化では呼ばない）。
  func addChangeObserver(_ handler: @escaping (HarnessAgentKind) -> Void) -> UUID {
    let id = UUID()
    changeObservers[id] = handler
    return id
  }

  func removeChangeObserver(_ id: UUID) {
    changeObservers.removeValue(forKey: id)
  }

  private func notifyContentChange(from old: HarnessCLIQuota, to new: HarnessCLIQuota) {
    guard new.state != old.state || new.pools != old.pools || new.overage != old.overage else {
      return
    }
    for handler in Array(changeObservers.values) {
      handler(new.kind)
    }
  }

  /// 従量課金枠の実行時拒否の後に、それより前に始まった取得へ合流せず `quota/status` を新しい世代で取り直す
  /// （古い応答で過渡的な証跡を消さないため）。
  func forceLiveRefreshAfterRuntimeRejection(_ kind: HarnessAgentKind) {
    if let running = currentRefresh.removeValue(forKey: kind) {
      running.task.cancel()
      finishRefreshing(kind)
    }
    enqueueRefresh(kind: kind, policy: .liveOnly(cooldown: 0))
  }
}
