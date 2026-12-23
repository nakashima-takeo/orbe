import Foundation

extension HarnessConversationDatabase {
  func hasConversation(id: String) throws -> Bool {
    try db.select("SELECT 1 FROM conversations WHERE id = ? LIMIT 1", [.text(id)]) { _ in true }
      .first ?? false
  }

  func replaceStash(_ items: [HarnessStashItem], conversationId: String) throws {
    try db.run("DELETE FROM stashes WHERE conversation_id = ?", [.text(conversationId)])
    for item in items {
      try db.run(
        "INSERT INTO stashes (conversation_id, seq, text) VALUES (?, ?, ?)",
        [.text(conversationId), .integer(Int64(item.seq)), .text(item.text)])
    }
  }

  func loadStash(conversationId: String) throws -> [HarnessStashItem] {
    try db.select(
      "SELECT seq, text FROM stashes WHERE conversation_id = ? ORDER BY seq DESC",
      [.text(conversationId)]
    ) { statement in
      guard let text = statement.text(at: 1) else { throw Self.corrupt("invalid stash row") }
      return HarnessStashItem(seq: statement.int(at: 0), text: text)
    }
  }
}
