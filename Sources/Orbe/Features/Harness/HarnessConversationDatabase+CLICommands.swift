import Foundation
import os

extension HarnessConversationDatabase {
  func upsertCLICommands(
    _ commands: [HarnessACPAvailableCommand],
    kind: HarnessAgentKind,
    cwd: String,
    updatedAt: Date,
    limit: Int
  ) throws {
    try db.run(
      """
      INSERT INTO cli_commands (kind, cwd, commands_json, updated_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(kind, cwd) DO UPDATE SET
        commands_json = excluded.commands_json,
        updated_at = excluded.updated_at
      """,
      [.text(kind.rawValue), .text(cwd), .text(try encodeJSON(commands)), .date(updatedAt)]
    )
    try db.run(
      """
      DELETE FROM cli_commands WHERE rowid NOT IN (
        SELECT rowid FROM cli_commands ORDER BY updated_at DESC, rowid DESC LIMIT ?
      )
      """,
      [.integer(Int64(limit))]
    )
  }

  func loadCLICommands(
    kind: HarnessAgentKind, cwd: String
  ) throws -> [HarnessACPAvailableCommand]? {
    let rows = try db.select(
      "SELECT commands_json FROM cli_commands WHERE kind = ? AND cwd = ?",
      [.text(kind.rawValue), .text(cwd)]
    ) { $0.text(at: 0) }
    guard let row = rows.first else { return nil }
    guard let json = row, let raw = HarnessJSONValue.parse(line: Data(json.utf8))?.arrayValue else {
      Log.harness.warning("ignoring corrupt cli_commands row")
      return nil
    }
    return HarnessACPDecode.availableCommands(raw)
  }
}
