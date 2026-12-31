import Foundation

struct SentMessages: Equatable {
  struct Message: Equatable {
    let text: String
    let sentAt: Date

    init?(_ raw: String, sentAt: Date) {
      guard
        let line = TextSanitizer.sanitizeOptionalTitle(raw, limit: SentMessages.maxTextLength)
      else { return nil }
      text = line.split(separator: " ").joined(separator: " ")
      self.sentAt = sentAt
    }
  }

  static let maxTextLength = 2000

  let all: [Message]
  let first: Message
  let last: Message

  var count: Int { all.count }

  init?(_ messages: [Message]) {
    guard let first = messages.first, let last = messages.last else { return nil }
    all = messages
    self.first = first
    self.last = last
  }
}
