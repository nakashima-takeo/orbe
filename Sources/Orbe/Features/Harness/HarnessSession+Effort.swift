import Foundation

enum HarnessConfigChange: Equatable, Sendable {
  case model
  case effort
}

extension HarnessSession {
  var pendingEffort: String? {
    guard effortAwaitsNextTurn, let desiredEffort,
      let reported = connection?.reportedConfig().effort, reported.value != desiredEffort
    else { return nil }
    return desiredEffort
  }

  var usedEffort: String? {
    guard let connection else {
      return transcript.committed.lastUsedEffort(kind: kind, model: currentModel)
    }
    let reported = connection.reportedConfig()
    guard (reported.model ?? currentModel) == currentModel else { return nil }
    return reported.effort?.value
  }

  var effortRecord: HarnessEffortRecord? {
    guard let usedEffort else { return nil }
    return desiredEffort.map(HarnessEffortRecord.desired) ?? .reported(usedEffort)
  }

  func effortRule(
    _ scene: HarnessEffortRule.Scene, targetKind: HarnessAgentKind? = nil,
    connected: HarnessProbeSource? = nil
  ) -> HarnessEffortRule {
    HarnessEffortRule(
      scene: scene,
      policy: host?.effortPolicy(for: targetKind ?? kind, connected: connected)
        ?? HarnessEffortPolicy())
  }

  func applyEffortAfterModel(
    _ choice: HarnessEffortChoice? = nil, on conn: HarnessACPConnection
  ) async throws -> String? {
    let rule = effortRule(
      .modelSwitch(choice, currentEffort: desiredEffort), connected: conn.probeSource)
    return try await conn.applyEffort(rule) { query in await self.awaitEffortQuery(query) }
  }

  func cancelEffortQuery() {
    effortQuery?.cancel()
  }

  private func awaitEffortQuery(_ query: Task<String?, Never>) async -> String? {
    effortQuery = query
    if stopped || turn?.cancelled != nil { query.cancel() }
    host?.onSessionStateChanged(self)
    let value = await query.value
    effortQuery = nil
    host?.onSessionStateChanged(self)
    return value
  }
}

extension [HarnessEntry] {
  func lastUsedEffort(kind: HarnessAgentKind, model: String?) -> String? {
    for entry in reversed() {
      if case .outcome(.completed(_, _, _, let meta?)) = entry {
        return meta.kind == kind && meta.model == model ? meta.effort : nil
      }
    }
    return nil
  }
}
