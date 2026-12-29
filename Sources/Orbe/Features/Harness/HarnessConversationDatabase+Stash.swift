import Foundation

extension HarnessConversationDatabase {
  func deleteConversationDraftData(conversationId: String) throws {
    try db.run("DELETE FROM stashes WHERE conversation_id = ?", [.text(conversationId)])
    try db.run("DELETE FROM composer_drafts WHERE conversation_id = ?", [.text(conversationId)])
  }

  func pruneOrphanedDraftData(holding: Set<String>) throws {
    let ids = try db.select(
      """
      SELECT conversation_id FROM stashes
      WHERE conversation_id NOT IN (SELECT id FROM conversations)
      UNION
      SELECT conversation_id FROM composer_drafts
      WHERE conversation_id NOT IN (SELECT id FROM conversations)
      """, []
    ) { row in
      guard let id = row.uuid(at: 0) else { throw Self.corrupt("invalid conversation id") }
      return id.uuidString
    }
    for id in ids where !holding.contains(id) {
      try deleteConversationDraftData(conversationId: id)
    }
  }

  func hasConversation(id: String) throws -> Bool {
    try db.select("SELECT 1 FROM conversations WHERE id = ? LIMIT 1", [.text(id)]) { _ in true }
      .first ?? false
  }

  func replaceStash(_ items: [HarnessStashItem], scope: HarnessConversationScope) throws {
    switch scope {
    case .conversation(let id):
      try db.run("DELETE FROM stashes WHERE conversation_id = ?", [.uuid(id)])
      for item in items {
        try db.run(
          "INSERT INTO stashes (conversation_id, seq, text) VALUES (?, ?, ?)",
          [.uuid(id), .integer(Int64(item.seq)), .text(item.text)])
      }
    case .home:
      try db.run("DELETE FROM home_stashes", [])
      for item in items {
        try db.run(
          "INSERT INTO home_stashes (seq, text) VALUES (?, ?)",
          [.integer(Int64(item.seq)), .text(item.text)])
      }
    }
  }

  func loadStash(scope: HarnessConversationScope) throws -> [HarnessStashItem] {
    let (source, values): (String, [SQLiteValue]) =
      switch scope {
      case .conversation(let id): ("stashes WHERE conversation_id = ?", [.uuid(id)])
      case .home: ("home_stashes", [])
      }
    return try db.select(
      "SELECT seq, text, \(Self.validStashItem) FROM \(source) ORDER BY seq DESC", values
    ) { row in
      guard row.int(at: 2) == 1, let text = row.text(at: 1) else {
        throw Self.corrupt("invalid stash row")
      }
      return HarnessStashItem(seq: row.int(at: 0), text: text)
    }
  }

  func loadComposerDraft(scope: HarnessConversationScope) throws -> String? {
    let (source, values): (String, [SQLiteValue]) =
      switch scope {
      case .conversation(let id): ("composer_drafts WHERE conversation_id = ?", [.uuid(id)])
      case .home: ("home_composer_draft WHERE singleton = 1", [])
      }
    return try db.select(
      "SELECT text, \(Self.validDraftText) FROM \(source)", values
    ) { row in
      guard row.int(at: 1) == 1, let text = row.text(at: 0) else {
        throw Self.corrupt("invalid composer draft")
      }
      return text
    }.first
  }

  func replaceComposerDraft(_ text: String?, scope: HarnessConversationScope) throws {
    if let text {
      try upsertComposerDraft(text, scope: scope)
    } else {
      try deleteComposerDraft(scope: scope)
    }
  }

  func upsertComposerDraft(_ text: String, scope: HarnessConversationScope) throws {
    switch scope {
    case .conversation(let id):
      try db.run(
        """
        INSERT INTO composer_drafts (conversation_id, text) VALUES (?, ?)
        ON CONFLICT(conversation_id) DO UPDATE SET text = excluded.text
        """, [.uuid(id), .text(text)])
    case .home:
      try db.run(
        """
        INSERT INTO home_composer_draft (singleton, text) VALUES (1, ?)
        ON CONFLICT(singleton) DO UPDATE SET text = excluded.text
        """, [.text(text)])
    }
  }

  func deleteComposerDraft(scope: HarnessConversationScope) throws {
    switch scope {
    case .conversation(let id):
      try db.run("DELETE FROM composer_drafts WHERE conversation_id = ?", [.uuid(id)])
    case .home:
      try db.run("DELETE FROM home_composer_draft WHERE singleton = 1", [])
    }
  }
}
