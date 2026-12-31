struct Conversation: Equatable, Sendable {
  struct Response: Equatable, Sendable {
    var text: Excerpt
    var answersPrompt = true
  }

  var prompt: Excerpt?
  var response: Response?
  var message: String?
  var isAwaitingResponse = false

  var isEmpty: Bool { prompt == nil && response == nil && message == nil }
}
