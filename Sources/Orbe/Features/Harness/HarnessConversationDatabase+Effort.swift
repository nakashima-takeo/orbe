import Foundation
import os

extension HarnessConversationDatabase {
  func upsertEffortCandidates(
    _ candidates: HarnessEffortCandidates, kind: HarnessAgentKind, model: String, updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO effort_candidates
        (kind, model, options_json, recommended, is_fetched, updated_at)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(kind, model) DO UPDATE SET
        options_json = excluded.options_json,
        recommended = excluded.recommended,
        is_fetched = excluded.is_fetched,
        updated_at = excluded.updated_at
      """,
      [
        .text(kind.rawValue), .text(model), .text(try encodeJSON(candidates.options)),
        .optional(candidates.recommended), .integer(candidates.isFetched ? 1 : 0), .date(updatedAt),
      ]
    )
  }

  func deleteEffortCandidates(kind: HarnessAgentKind, model: String) throws {
    try db.run(
      "DELETE FROM effort_candidates WHERE kind = ? AND model = ?",
      [.text(kind.rawValue), .text(model)])
  }

  func loadEffortCandidates() throws -> [HarnessAgentKind: [String: HarnessEffortCandidates]] {
    var candidates: [HarnessAgentKind: [String: HarnessEffortCandidates]] = [:]
    let sql = "SELECT kind, model, options_json, recommended, is_fetched FROM effort_candidates"
    _ = try db.select(sql, []) { statement in
      guard let kind = statement.text(at: 0).flatMap(HarnessAgentKind.init(rawValue:)),
        let model = statement.text(at: 1), let optionsJSON = statement.text(at: 2),
        let options = try? decoder.decode(
          [HarnessEffortOption].self, from: Data(optionsJSON.utf8))
      else {
        Log.harness.warning("ignoring corrupt effort_candidates row")
        return
      }
      candidates[kind, default: [:]][model] = HarnessEffortCandidates(
        options: options, recommended: statement.text(at: 3),
        isFetched: statement.int(at: 4) == 1)
    }
    return candidates
  }
}
