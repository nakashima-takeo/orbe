import Foundation
import OrbeJobCore

extension JobDatabase {
  static let migrations = [
    StateDatabase.Migration(from: 1) { _ in },
    StateDatabase.Migration(from: 2) { db in
      try migrateDefinitions(db, table: "jobs", key: "number") { .integer($0.int64(at: 0)) }
      try migrateDefinitions(db, table: "runs", key: "id") { $0.text(at: 0).map(SQLiteValue.text) }
    },
    StateDatabase.Migration(from: 3) { db in
      try db.exec("ALTER TABLE triggers ADD COLUMN condition_error_at INTEGER")
      try db.run(
        "UPDATE triggers SET condition_error_at = ?1 WHERE condition_error IS NOT NULL",
        [.date(Date())])
    },
  ]

  private static func migrateDefinitions(
    _ db: SQLiteDatabase, table: String, key: String, readKey: (SQLiteStatement) -> SQLiteValue?
  ) throws {
    let updates = try db.select(
      "SELECT \(key), definition_json FROM \(table)", []
    ) { row -> [SQLiteValue]? in
      guard let id = readKey(row), let raw = row.text(at: 1),
        case .object(var root) = try? OrbeJobCore.JSONValue(json: Data(raw.utf8)),
        case .array(var steps) = root["steps"]
      else { return nil }
      var changed = false
      for index in steps.indices {
        guard case .object(var step) = steps[index], step["kind"] == .string("harness"),
          step["agent"] == nil, let name = step.removeValue(forKey: "role")
        else { continue }
        step["agent"] = name
        steps[index] = .object(step)
        changed = true
      }
      guard changed else { return nil }
      root["steps"] = .array(steps)
      return [.text(OrbeJobCore.JSONValue.object(root).compactText), id]
    }
    for case let values? in updates {
      try db.run("UPDATE \(table) SET definition_json = ? WHERE \(key) = ?", values)
    }
  }
}
