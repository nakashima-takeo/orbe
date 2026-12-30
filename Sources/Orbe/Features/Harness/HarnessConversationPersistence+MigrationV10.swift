import Foundation

extension HarnessConversationPersistence {
  static let migrationV10 = StateDatabase.Migration(from: 9) { db in
    try db.exec(
      """
      CREATE TABLE sessions_v10 (
        conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
        id TEXT NOT NULL CHECK (length(id) > 0),
        seq INTEGER NOT NULL CHECK (seq >= 1),
        kind TEXT NOT NULL CHECK (kind IN ('claude', 'codex', 'agy')),
        parent_id TEXT,
        agent TEXT,
        agent_source TEXT CHECK (agent_source IN ('user', 'repository')),
        model TEXT,
        agent_session_id TEXT NOT NULL CHECK (length(agent_session_id) > 0),
        auto_fallback_disabled INTEGER NOT NULL DEFAULT 0 CHECK (auto_fallback_disabled IN (0, 1)),
        effort TEXT CHECK (effort IS NULL OR length(effort) > 0),
        PRIMARY KEY (conversation_id, id),
        UNIQUE (conversation_id, seq),
        FOREIGN KEY (conversation_id, parent_id)
          REFERENCES sessions(conversation_id, id) ON DELETE CASCADE,
        CHECK ((id = 's1') = (parent_id IS NULL)),
        CHECK (parent_id IS NULL OR parent_id <> id),
        CHECK (
          (agent IS NULL AND agent_source IS NULL)
          OR (agent IS NOT NULL AND length(agent) > 0 AND agent_source IS NOT NULL)
        )
      );
      INSERT INTO sessions_v10 (
        conversation_id, id, seq, kind, parent_id, agent, agent_source, model, agent_session_id,
        auto_fallback_disabled, effort
      )
      SELECT conversation_id, id, seq, kind, parent_id, role, role_source, model, agent_session_id,
        auto_fallback_disabled, effort FROM sessions;
      DROP TABLE sessions;
      ALTER TABLE sessions_v10 RENAME TO sessions;
      """)
    let updates = try db.select(
      """
      SELECT conversation_id, session_id, seq, entry_type, payload_json FROM entries
      WHERE entry_type IN ('connected', 'agent-started', 'tool-rejected', 'parent-handoff')
      """, []
    ) { row -> [SQLiteValue]? in
      guard let conversation = row.text(at: 0), let session = row.text(at: 1),
        let type = row.text(at: 3), let payload = row.text(at: 4),
        let updated = migratedPayload(payload, type: type)
      else { return nil }
      return [.text(updated), .text(conversation), .text(session), .integer(row.int64(at: 2))]
    }
    for case let values? in updates {
      try db.run(
        """
        UPDATE entries SET payload_json = ?1
        WHERE conversation_id = ?2 AND session_id = ?3 AND seq = ?4
        """, values)
    }
  }

  private static func migratedPayload(_ payload: String, type: String) -> String? {
    guard var object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
    else { return nil }
    switch type {
    case "connected", "agent-started":
      var changed = false
      if type == "connected", object["acpAgent"] == nil,
        let acp = object.removeValue(forKey: "agent")
      {
        object["acpAgent"] = acp
        changed = true
      }
      for (old, new) in [("role", "agent"), ("roleSource", "agentSource")] {
        guard let value = object.removeValue(forKey: old) else { continue }
        if object[new] == nil { object[new] = value }
        changed = true
      }
      guard changed else { return nil }
    case "tool-rejected":
      switch object["reason"] as? String {
      case "role-unavailable": object["reason"] = "agent-unavailable"
      case "role-skill-unavailable": object["reason"] = "skill-unavailable"
      default: return nil
      }
    case "parent-handoff":
      guard migrateChildren(in: &object) else { return nil }
    default: return nil
    }
    // 範囲外の数値は無限大として読み込まれ、書き出すと捕捉できない例外になる。
    guard JSONSerialization.isValidJSONObject(object),
      let data = try? JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  private static func migrateChildren(in object: inout [String: Any]) -> Bool {
    guard var children = object["resumableChildren"] as? [[String: Any]] else { return false }
    var changed = false
    for index in children.indices {
      guard let value = children[index].removeValue(forKey: "role") else { continue }
      if children[index]["agent"] == nil { children[index]["agent"] = value }
      changed = true
    }
    guard changed else { return false }
    object["resumableChildren"] = children
    return true
  }
}
