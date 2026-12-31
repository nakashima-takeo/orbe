import Foundation

extension HarnessConversationStore {
  func lastExchange(of conversationId: UUID) throws -> LastExchange {
    let id = conversationId.uuidString
    do {
      return try read(id) { try $0.lastExchange(conversationId: id) }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }
}
