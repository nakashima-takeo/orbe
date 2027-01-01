import Foundation

extension HarnessUsageStore {
  struct AgyVerificationKey: Hashable {
    let workspaceId: UUID
    let customAdapterCommand: String?
    let target: HarnessAdapterCommand
  }

  @MainActor
  final class RunningAgyVerification {
    let operation: RefreshOperation
    var isCancelled = false
    var supersededBy: RunningAgyVerification?

    var serial: UInt64 { operation.serial }
    var task: RefreshTask { operation.task }

    init(operation: RefreshOperation) {
      self.operation = operation
    }
  }

  private struct VerificationGeneration: Equatable {
    let global: UInt64
    let workspace: UInt64
  }

  @discardableResult
  func detachRefresh(_ key: RefreshKey) -> RunningRefresh? {
    guard let running = currentRefresh.removeValue(forKey: key) else { return nil }
    if !latestAgyVerification.values.contains(where: { $0.serial == running.operation.serial }) {
      running.operation.task.cancel()
    }
    return running
  }

  private func verificationGeneration(for key: AgyVerificationKey) -> VerificationGeneration {
    VerificationGeneration(
      global: adapterConfiguration.globalGeneration(for: .agy),
      workspace: adapterConfiguration.workspaceGeneration(for: .agy, workspaceId: key.workspaceId))
  }

  func verifyAgyQuotaExhaustion(
    forModel modelId: String?, workspaceId: UUID, usage: HarnessAgyUsageCommand
  ) async -> HarnessAgyExhaustionVerification {
    guard !isTerminating, !isAdapterMutating(.agy) else { return .inconclusive }
    let key = AgyVerificationKey(
      workspaceId: workspaceId, customAdapterCommand: usage.customAdapterCommand,
      target: usage.adapterCommand.target)
    let generation = verificationGeneration(for: key)
    var running = beginAgyVerification(usage, key: key, generation: generation)
    while true {
      let result: HarnessCLIQuota?
      do {
        result = try await HarnessTaskWait.value(of: running.task)
      } catch {
        return .inconclusive
      }
      guard !isTerminating, !Task.isCancelled, generation == verificationGeneration(for: key),
        !running.isCancelled
      else { return .inconclusive }
      if let next = running.supersededBy {
        running = next
        continue
      }
      guard let quota = result, quota.state == .loaded else { return .inconclusive }
      let summary = quota.exhaustionSummary(
        forModel: modelId, hints: modelHintsProvider(), at: now())
      guard summary.isExhausted else { return .notExhausted }
      let target = AgyTarget.resolved(key.target)
      let snapshot =
        agyUsageByTarget[target]?.merging(
          quota, since: running.serial, preserving: summary.exhaustedPools) ?? quota
      return .exhausted(
        verified: .init(quota: snapshot, querySerial: running.serial), summary: summary)
    }
  }

  private func beginAgyVerification(
    _ usage: HarnessAgyUsageCommand, key: AgyVerificationKey, generation: VerificationGeneration
  ) -> RunningAgyVerification {
    let previousVerification = latestAgyVerification[key]
    let refreshKey = RefreshKey(
      kind: .agy, agyCommand: key.customAdapterCommand, adapter: key.target)
    let previous = detachRefresh(refreshKey)
    beginProbe(.agy)
    let serial = beginRefreshing(refreshKey)
    let task = RefreshTask { @MainActor [weak self] in
      guard let self else { return nil }
      defer {
        self.inFlight[serial] = nil
        if self.currentRefresh[refreshKey]?.operation.serial == serial {
          self.currentRefresh[refreshKey] = nil
        }
        if self.latestAgyVerification[key]?.serial == serial {
          self.latestAgyVerification[key] = nil
        }
        self.finishRefreshingIfIdle(.agy)
      }
      let outcome = await self.provider.fetchAgyQuota(usage)
      self.endProbe(.agy)
      let refresh = self.currentRefresh[refreshKey]
      let ownsRefresh = refresh?.operation.serial == serial
      let verifies =
        self.latestAgyVerification[key]?.serial == serial
        && generation == self.verificationGeneration(for: key)
      guard !Task.isCancelled, !self.isTerminating, verifies || ownsRefresh else { return nil }
      return self.applyStandaloneOutcome(
        .init(outcome: outcome, adapterCommand: usage.adapterCommand),
        for: refreshKey, isManual: ownsRefresh && refresh?.isManual == true,
        refreshSerial: serial, connected: true)
    }
    let operation = RefreshOperation(serial: serial, task: task)
    let verification = RunningAgyVerification(operation: operation)
    previousVerification?.supersededBy = verification
    previousVerification?.task.cancel()
    if let previous, previous.hasRequesters {
      previous.operation = operation
      previous.isConnected = true
      currentRefresh[refreshKey] = previous
    }
    latestAgyVerification[key] = verification
    inFlight[serial] = task
    return verification
  }

  func cancelAgyVerifications(matchingWorkspace workspaceId: UUID?) {
    for (key, running) in latestAgyVerification
    where workspaceId == nil || key.workspaceId == workspaceId {
      running.isCancelled = true
      latestAgyVerification[key] = nil
      let refreshKey = RefreshKey(
        kind: .agy, agyCommand: key.customAdapterCommand, adapter: key.target)
      if let refresh = currentRefresh[refreshKey], refresh.operation.serial == running.serial {
        if workspaceId != nil, refresh.hasRequesters { continue }
        currentRefresh[refreshKey] = nil
      }
      running.task.cancel()
    }
    finishRefreshingIfIdle(.agy)
  }
}
