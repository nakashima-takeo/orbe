import Foundation

extension HarnessUsageStore {
  struct AgyVerificationKey: Hashable {
    let workspaceId: UUID
    let customAdapterCommand: String?
    let target: HarnessAdapterCommand
  }

  @discardableResult
  func detachRefresh(_ key: RefreshKey) -> RunningRefresh? {
    guard let running = currentRefresh.removeValue(forKey: key) else { return nil }
    if !latestAgyVerification.values.contains(where: { $0.serial == running.operation.serial }) {
      running.operation.task.cancel()
    }
    return running
  }

  private func source(for key: AgyVerificationKey) -> HarnessProbeSource {
    probeSource(
      for: .agy, workspaceId: key.workspaceId, customAdapterCommand: key.customAdapterCommand)
  }

  func verifyAgyQuotaExhaustion(
    forModel modelId: String?, workspaceId: UUID, usage: HarnessAgyUsageCommand
  ) async -> HarnessAgyExhaustionVerification {
    guard !isTerminating, !isAdapterMutating(.agy) else { return .inconclusive }
    let key = AgyVerificationKey(
      workspaceId: workspaceId, customAdapterCommand: usage.customAdapterCommand,
      target: usage.adapterCommand.target)
    let generation = source(for: key)
    var running = beginAgyVerification(usage, key: key, generation: generation)
    while true {
      let result: HarnessCLIQuota?
      do {
        result = try await HarnessTaskWait.value(of: running.task)
      } catch {
        return .inconclusive
      }
      guard !isTerminating, !Task.isCancelled, generation == source(for: key),
        let latest = latestAgyVerification[key]
      else { return .inconclusive }
      if latest.serial != running.serial {
        running = latest
        continue
      }
      guard let quota = result, quota.state == .loaded else { return .inconclusive }
      let summary = quota.exhaustionSummary(
        forModel: modelId, hints: modelHintsProvider(), at: now())
      guard summary.isExhausted else { return .notExhausted }
      return .exhausted(quota: quota, summary: summary)
    }
  }

  private func beginAgyVerification(
    _ usage: HarnessAgyUsageCommand, key: AgyVerificationKey, generation: HarnessProbeSource
  ) -> RefreshOperation {
    latestAgyVerification[key]?.task.cancel()
    let refreshKey = RefreshKey(kind: .agy, agyCommand: key.customAdapterCommand)
    let previous =
      currentRefresh[refreshKey]?.agyAdapterCommand.hasSameTarget(as: key.target) == true
      ? detachRefresh(refreshKey) : nil
    beginProbe(.agy)
    let serial = beginRefreshing(refreshKey, adapterCommand: usage.adapterCommand)
    let task = RefreshTask { @MainActor [weak self] in
      guard let self else { return nil }
      defer {
        self.inFlight[serial] = nil
        if self.currentRefresh[refreshKey]?.operation.serial == serial {
          self.currentRefresh[refreshKey] = nil
        }
        self.finishRefreshingIfIdle(.agy)
      }
      let outcome = await self.provider.fetchAgyQuota(usage)
      self.endProbe(.agy)
      let refresh = self.currentRefresh[refreshKey]
      let ownsRefresh = refresh?.operation.serial == serial
      let verifies =
        self.latestAgyVerification[key]?.serial == serial && generation == self.source(for: key)
      guard !Task.isCancelled, !self.isTerminating, verifies || ownsRefresh else { return nil }
      if let usage = self.agyUsageByCommand[key.customAdapterCommand],
        usage.lastRefreshSerial > serial, usage.adapterCommand.hasSameTarget(as: key.target)
      {
        return self.confirmedQuota(from: outcome, for: .agy)
      }
      return self.applyStandaloneOutcome(
        .init(outcome: outcome, adapterCommand: usage.adapterCommand),
        for: refreshKey, isManual: ownsRefresh && refresh?.isManual == true,
        refreshSerial: ownsRefresh ? serial : nil)
    }
    let running = RefreshOperation(serial: serial, task: task)
    if let previous, previous.hasRequesters {
      previous.operation = running
      currentRefresh[refreshKey] = previous
    }
    latestAgyVerification[key] = running
    inFlight[serial] = task
    return running
  }

  func cancelAgyVerifications(matchingWorkspace workspaceId: UUID?) {
    for (key, running) in latestAgyVerification
    where workspaceId == nil || key.workspaceId == workspaceId {
      latestAgyVerification[key] = nil
      let refreshKey = RefreshKey(kind: .agy, agyCommand: key.customAdapterCommand)
      if let refresh = currentRefresh[refreshKey], refresh.operation.serial == running.serial {
        if workspaceId != nil, refresh.hasRequesters { continue }
        currentRefresh[refreshKey] = nil
      }
      running.task.cancel()
    }
    finishRefreshingIfIdle(.agy)
  }
}
