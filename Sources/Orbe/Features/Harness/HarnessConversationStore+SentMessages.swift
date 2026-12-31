extension HarnessConversationStore {
  func sentMessages(in conversationId: String) throws -> SentMessages? {
    do {
      return try read(conversationId) { try $0.sentMessages(in: conversationId) }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }
}
