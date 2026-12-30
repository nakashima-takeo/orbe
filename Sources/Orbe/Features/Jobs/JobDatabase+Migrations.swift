import Foundation
import OrbeJobCore

extension JobDatabase {
  static let migrations = [
    StateDatabase.Migration(from: 1) { _ in },
    StateDatabase.Migration(from: 2) { db in
      try migrateDefinitions(db, table: "jobs", key: "number") { .integer($0.int64(at: 0)) }
      try migrateDefinitions(db, table: "runs", key: "id") { $0.text(at: 0).map(SQLiteValue.text) }
    },
  ]

  private static func migrateDefinitions(
    _ db: SQLiteDatabase, table: String, key: String, readKey: (SQLiteStatement) -> SQLiteValue?
  ) throws {
    let rows = try db.prepare("SELECT \(key), definition_json FROM \(table)")
    while try rows.step() {
      guard let id = readKey(rows), let raw = rows.text(at: 1),
        case .object(var root) = try? OrbeJobCore.JSONValue(json: Data(raw.utf8)),
        case .array(var steps) = root["steps"]
      else { continue }
      var changed = false
      for index in steps.indices {
        guard case .object(var step) = steps[index], step["kind"] == .string("harness"),
          step["agent"] == nil, let name = step.removeValue(forKey: "role")
        else { continue }
        step["agent"] = name
        steps[index] = .object(step)
        changed = true
      }
      guard changed else { continue }
      root["steps"] = .array(steps)
      try db.run(
        "UPDATE \(table) SET definition_json = ? WHERE \(key) = ?",
        [.text(OrbeJobCore.JSONValue.object(root).compactText), id])
    }
  }
}
