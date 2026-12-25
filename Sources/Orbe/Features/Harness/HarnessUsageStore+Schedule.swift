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
    let autoRefreshTTL: TimeInterval
    let failedRetryCooldown: TimeInterval
    let turnEndLiveCooldown: TimeInterval
    let turnEndStandaloneCooldown: TimeInterval
    let liveQuotaTimeout: TimeInterval
    let standaloneProbeTimeout: TimeInterval
  }

  enum RefreshPolicy: Equatable {
    case manualForce
    case staleAuto
    case liveOnly(cooldown: TimeInterval)
    case standaloneCooldowned(cooldown: TimeInterval)
  }

  struct Schedule {
    let configuration: Configuration
    private var confirmed: [HarnessAgentKind: TimeInterval] = [:]
    private var failed: [HarnessAgentKind: TimeInterval] = [:]
    private var updated: [HarnessAgentKind: TimeInterval] = [:]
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
