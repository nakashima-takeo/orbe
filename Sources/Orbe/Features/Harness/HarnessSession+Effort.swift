import Foundation

enum HarnessConfigChange: Equatable, Sendable {
  case model
  case effort
}

extension HarnessSession {
  var pendingEffort: String? {
    guard let desiredEffort, let connection, connection.lastSentEffort != desiredEffort,
      connection.reportedConfig().effort != nil
    else { return nil }
    return desiredEffort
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
