import Foundation

extension HarnessConversationDatabase {
  func appendInputHistory(cwd: String, text: String, createdAt: Date, limit: Int) throws -> Bool {
    let cap = max(0, limit)
    if cap == 0 {
      try db.run("DELETE FROM input_history WHERE cwd = ?", [.text(cwd)])
      return false
    }
    let latest = try db.select(
      "SELECT text FROM input_history WHERE cwd = ? ORDER BY id DESC LIMIT 1",
      [.text(cwd)]
    ) { $0.text(at: 0) }.first.flatMap { $0 }
    if latest == text { return false }

    try db.run(
      "INSERT INTO input_history (cwd, text, created_at) VALUES (?, ?, ?)",
      [.text(cwd), .text(text), .date(createdAt)]
    )
    try db.run(
      """
      DELETE FROM input_history
      WHERE cwd = ? AND id NOT IN (
        SELECT id FROM input_history WHERE cwd = ? ORDER BY id DESC LIMIT ?
      )
      """,
      [.text(cwd), .text(cwd), .integer(Int64(cap))]
    )
    return true
  }

  func loadInputHistory(cwd: String, limit: Int? = nil) throws -> [HarnessInputHistoryItem] {
    let sql: String
    var values: [SQLiteValue] = [.text(cwd)]
    if let limit {
      sql =
        "SELECT id, cwd, text, created_at FROM input_history "
        + "WHERE cwd = ? ORDER BY id DESC LIMIT ?"
      values.append(.integer(Int64(max(0, limit))))
    } else {
      sql = "SELECT id, cwd, text, created_at FROM input_history WHERE cwd = ? ORDER BY id DESC"
    }
    return try db.select(sql, values) { statement in
      HarnessInputHistoryItem(
        id: statement.int64(at: 0),
        cwd: statement.text(at: 1) ?? cwd,
        text: statement.text(at: 2) ?? "",
        createdAt: statement.date(at: 3)
      )
    }
  }
}
