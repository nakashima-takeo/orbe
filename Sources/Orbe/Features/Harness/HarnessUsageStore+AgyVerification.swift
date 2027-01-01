import Foundation

extension HarnessUsageStore {
  struct AgyVerificationKey: Hashable {
    let workspaceId: UUID
    let customAdapterCommand: String?
    let target: HarnessAdapterCommand
  }

  struct AgyVerification {
    let serial: UInt64
    let task: RefreshTask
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

  private func targetsCurrentAdapter(_ usage: HarnessAgyUsageCommand) -> Bool {
    agyAdapterCommandProvider(usage.customAdapterCommand).hasSameTarget(as: usage.adapterCommand)
  }

  private func beginAgyVerification(
    _ usage: HarnessAgyUsageCommand, key: AgyVerificationKey, generation: HarnessProbeSource
  ) -> AgyVerification {
    latestAgyVerification[key]?.task.cancel()
    let refreshKey = RefreshKey(kind: .agy, agyCommand: key.customAdapterCommand)
    if targetsCurrentAdapter(usage) {
      currentRefresh.removeValue(forKey: refreshKey)?.task.cancel()
    }
    beginProbe(.agy)
    let serial = beginRefreshing(refreshKey, adapterCommand: usage.adapterCommand)
    let task = RefreshTask { @MainActor [weak self] in
      guard let self else { return nil }
      defer {
        self.inFlight[serial] = nil
        self.finishRefreshingIfIdle(.agy)
      }
      let outcome = await self.provider.fetchAgyQuota(usage)
      self.endProbe(.agy)
      guard !Task.isCancelled, !self.isTerminating,
        self.latestAgyVerification[key]?.serial == serial,
        generation == self.source(for: key)
      else { return nil }
      if let usage = self.agyUsageByCommand[key.customAdapterCommand],
        usage.lastRefreshSerial > serial, usage.adapterCommand.hasSameTarget(as: key.target)
      {
        return self.confirmedQuota(from: outcome, for: .agy)
      }
      return self.applyStandaloneOutcome(
        .init(outcome: outcome, adapterCommand: usage.adapterCommand),
        for: refreshKey, isManual: false)
    }
    let running = AgyVerification(serial: serial, task: task)
    latestAgyVerification[key] = running
    inFlight[serial] = task
    return running
  }

  func cancelAgyVerifications(matchingWorkspace workspaceId: UUID?) {
    for (key, running) in latestAgyVerification
    where workspaceId == nil || key.workspaceId == workspaceId {
      latestAgyVerification[key] = nil
      running.task.cancel()
    }
    finishRefreshingIfIdle(.agy)
  }
}
