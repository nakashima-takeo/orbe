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

  func sendEffortAwaitingTurn(on conn: HarnessACPConnection) async throws {
    let effort = desiredEffort
    if let pendingEffort { try await conn.sendEffortAcceptingRejection(pendingEffort) }
    if desiredEffort == effort { setDesiredEffort(effort) }
    host?.onSessionStateChanged(self)
  }

  var usedEffort: String? {
    guard let connection else {
      return transcript.committed.lastUsedEffort(kind: kind, model: currentModel)
    }
    let reported = connection.reportedConfig()
    guard (reported.model?.currentValue ?? currentModel) == currentModel else { return nil }
    return reported.effort?.value
  }

  func effortRule(_ scene: HarnessEffortRule.Scene) -> HarnessEffortRule {
    HarnessEffortRule(scene: scene, policy: host?.effortPolicy ?? HarnessEffortPolicy())
  }

  func applyEffortAfterModel(on conn: HarnessACPConnection) async throws -> String? {
    try await conn.applyEffort(effortRule(.modelSwitch(effort: desiredEffort))) { query in
      await self.awaitEffortQuery(query)
    }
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
