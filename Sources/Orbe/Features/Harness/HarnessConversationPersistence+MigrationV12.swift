import Foundation

extension HarnessConversationPersistence {
  static let migrationV12 = StateDatabase.Migration(from: 11) { db in
    try db.exec(
      """
      ALTER TABLE conversations
        ADD COLUMN next_turn_kind TEXT CHECK (next_turn_kind IN ('claude', 'codex', 'agy'));
      ALTER TABLE conversations
        ADD COLUMN next_turn_model TEXT CHECK (
          next_turn_model IS NULL OR (next_turn_kind IS NOT NULL AND length(next_turn_model) > 0)
        );
      ALTER TABLE conversations
        ADD COLUMN next_turn_effort TEXT CHECK (
          next_turn_effort IS NULL
          OR (next_turn_kind IS NOT NULL AND length(next_turn_effort) > 0)
        );
      """)
  }
}
