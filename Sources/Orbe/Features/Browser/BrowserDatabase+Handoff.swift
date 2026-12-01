import Foundation

/// 外部ブラウザ自動転送ホスト一覧（`external_handoff_hosts`）の書き込み。
extension BrowserDatabase {
  func upsertExternalHandoffHost(_ host: String, createdAt: Date) throws {
    try db.run(
      """
      INSERT INTO external_handoff_hosts (host, created_at)
      VALUES (?, ?)
      ON CONFLICT(host) DO UPDATE SET
        created_at = excluded.created_at
      """,
      [.text(host), Self.instant(createdAt)])
  }

  func deleteExternalHandoffHost(_ host: String) throws {
    try db.run("DELETE FROM external_handoff_hosts WHERE host = ?", [.text(host)])
  }
}
