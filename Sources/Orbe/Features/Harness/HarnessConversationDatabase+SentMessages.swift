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
        case .delivered(let items, _)? = try? decoder.decode(
          HarnessEntry.self, from: Data(payload.utf8))
      else { throw HarnessStoreError.corruptConversation(conversationId) }
      let sentAt = statement.date(at: 1)
      return items.filter(\.kind.isUserInput).compactMap {
        SentMessages.Message($0.shown, sentAt: sentAt)
      }
    }
    return SentMessages(messages.flatMap(\.self))
  }
}
