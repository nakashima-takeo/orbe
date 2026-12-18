import Foundation

extension HarnessUsageStore {
  struct Configuration: Sendable {
    static let `default` = Configuration(
      autoRefreshTTL: 300,
      failedRetryCooldown: 30,
      turnEndLiveCooldown: 15,
      turnEndStandaloneCooldown: 60,
      liveQuotaTimeout: 8,
      standaloneProbeTimeout: 10
    )
    /// 確定結果（未失効の `.loaded`・確定した `.unavailable`）を自動更新しない期間。
    let autoRefreshTTL: TimeInterval
    /// 一時失敗の後に自動更新を再試行するまでの期間。
    let failedRetryCooldown: TimeInterval
    /// ターン完了でライブ接続へ `quota/status` を再要求するまでの期間。
    let turnEndLiveCooldown: TimeInterval
    /// ターン完了で未接続時取得（`agy`）を再実行するまでの期間。
    let turnEndStandaloneCooldown: TimeInterval
    /// ライブ接続の `quota/status` 1 回分の上限時間。
    let liveQuotaTimeout: TimeInterval
    /// 未接続時取得 1 回分の上限時間。
    let standaloneProbeTimeout: TimeInterval
  }

  enum RefreshPolicy: Equatable {
    /// 手動更新・構成変更。間隔判定を無視し、未接続時取得を許す。
    case manualForce
    /// タブ表示時。確定結果は `autoRefreshTTL`、一時失敗は `failedRetryCooldown` の間は取得しない。
    case staleAuto
    /// ライブ接続があるときだけ取得し、未接続時取得へは切り替えない。直近の試行・一時失敗・確定結果
    /// （失効枠を含む `.loaded` を除く）・有効な使用量の受信から `cooldown` 以内なら取得しない。
    case liveOnly(cooldown: TimeInterval)
    /// 直近の取得・試行から `cooldown` 以内なら取得しない。
    case standaloneCooldowned(cooldown: TimeInterval)
  }

  /// CLI 別の取得時刻（単調時計）と、更新モードごとの取得可否判定。
  struct Schedule {
    let configuration: Configuration
    /// 確定結果（`.loaded` または `.unavailable`）を得た時刻。
    private var confirmed: [HarnessAgentKind: TimeInterval] = [:]
    /// 一時失敗の時刻（確定結果を得ると消える）。
    private var failed: [HarnessAgentKind: TimeInterval] = [:]
    /// 有効な使用量を受け取った時刻（ライブ通知・パッチを含む）。
    private var updated: [HarnessAgentKind: TimeInterval] = [:]
    /// 非同期取得を始めた時刻。
    private var attempted: [HarnessAgentKind: TimeInterval] = [:]

    init(configuration: Configuration) {
      self.configuration = configuration
    }

    mutating func reset(_ kind: HarnessAgentKind) {
      confirmed[kind] = nil
      failed[kind] = nil
      updated[kind] = nil
      attempted[kind] = nil
    }

    mutating func recordAttempt(_ kind: HarnessAgentKind, at uptime: TimeInterval) {
      attempted[kind] = uptime
    }

    mutating func recordConfirmed(_ kind: HarnessAgentKind, updated: Bool, at uptime: TimeInterval)
    {
      confirmed[kind] = uptime
      failed[kind] = nil
      if updated { self.updated[kind] = uptime }
    }

    mutating func recordUpdated(_ kind: HarnessAgentKind, at uptime: TimeInterval) {
      updated[kind] = uptime
    }

    mutating func recordFailed(_ kind: HarnessAgentKind, at uptime: TimeInterval) {
      failed[kind] = uptime
    }

    func shouldAttempt(
      kind: HarnessAgentKind,
      policy: RefreshPolicy,
      quota: HarnessCLIQuota,
      uptime: TimeInterval,
      now: Date
    ) -> Bool {
      let within: (TimeInterval?, TimeInterval) -> Bool = { stamp, interval in
        stamp.map { uptime - $0 < interval } ?? false
      }
      let isFreshLoaded = quota.state == .loaded && !quota.hasExpiredWindow(at: now)
      switch policy {
      case .manualForce:
        return true
      case .staleAuto:
        if let failedAt = failed[kind], failedAt >= (confirmed[kind] ?? -.infinity) {
          return !within(failedAt, configuration.failedRetryCooldown)
        }
        guard within(confirmed[kind], configuration.autoRefreshTTL) else { return true }
        return quota.state == .loaded && !isFreshLoaded
      case .liveOnly(let cooldown):
        if within(failed[kind], cooldown) || within(attempted[kind], cooldown) { return false }
        let isSettled = quota.state != .loaded || isFreshLoaded
        if isSettled && within(confirmed[kind], cooldown) { return false }
        return !(isFreshLoaded && within(updated[kind], cooldown))
      case .standaloneCooldowned(let cooldown):
        return !within(updated[kind], cooldown) && !within(attempted[kind], cooldown)
      }
    }
  }

  /// 接続を維持したまま、上限時間を超えた `quota/status` を取り消す。
  static func fetchLiveQuota(
    _ conn: HarnessACPConnection,
    timeout: TimeInterval
  ) async -> Result<HarnessACPQuotaStatus, Error> {
    do {
      let status = try await withThrowingTaskGroup(of: HarnessACPQuotaStatus?.self) { group in
        group.addTask { try await conn.fetchQuotaStatus() }
        group.addTask {
          try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
          return nil
        }
        defer { group.cancelAll() }
        guard let first = try await group.next(), let status = first else {
          throw CancellationError()
        }
        return status
      }
      return .success(status)
    } catch {
      return .failure(error)
    }
  }
}
