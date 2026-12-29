import Foundation

extension HarnessConfigDatabase {
  func upsertDefaultEffort(
    _ effort: String, kind: HarnessAgentKind, model: String, updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO default_efforts (agent, model, effort, updated_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(agent, model) DO UPDATE SET
        effort = excluded.effort,
        updated_at = excluded.updated_at
      """,
      [.text(kind.rawValue), .text(model), .text(effort), .date(updatedAt)]
    )
  }

  func deleteDefaultEffort(kind: HarnessAgentKind, model: String) throws {
    try db.run(
      "DELETE FROM default_efforts WHERE agent = ? AND model = ?",
      [.text(kind.rawValue), .text(model)])
  }

  func loadAndVerifyDefaultEfforts() throws -> [HarnessAgentKind: [String: String]] {
    var efforts: [HarnessAgentKind: [String: String]] = [:]
    let sql = "SELECT agent, model, effort, updated_at FROM default_efforts"
    _ = try db.select(sql, []) { statement in
      guard let agent = statement.text(at: 0).flatMap(HarnessAgentKind.init(rawValue:)),
        let model = statement.text(at: 1), HarnessIdentifier.isValidModelName(model),
        let effort = statement.text(at: 2), HarnessIdentifier.isValidModelName(effort),
        statement.optionalInt64(at: 3) != nil
      else { throw Self.corrupt("invalid default_efforts row") }
      efforts[agent, default: [:]][model] = effort
    }
    return efforts
  }
}
