import Foundation

extension HarnessConversationDatabase {
  func sentMessages(in conversationId: String) throws -> SentMessages? {
    let messages = try db.select(
      """
      SELECT payload_json, created_at FROM entries
      WHERE conversation_id = ? AND session_id = 's1' AND entry_type = 'delivered'
      ORDER BY seq ASC
      """,
      [.text(conversationId)]
    ) { statement -> [SentMessages.Message] in
      guard let payload = statement.text(at: 0),
        case .delivered(let items)? = try? decoder.decode(
          HarnessEntry.self, from: Data(payload.utf8))
      else { throw HarnessStoreError.corruptConversation(conversationId) }
      let sentAt = statement.date(at: 1)
      return items.compactMap { item in
        switch item.kind {
        case .human, .skill: SentMessages.Message(item.shown, sentAt: sentAt)
        default: nil
        }
      }
    }
    return SentMessages(messages.flatMap(\.self))
  }
}
