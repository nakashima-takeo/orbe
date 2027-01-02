struct Conversation: Equatable, Sendable {
  struct Response: Hashable, Sendable {
    var text: Excerpt
    var answersPrompt = true
  }

  var prompt: Excerpt?
  var response: Response?
  var message: String?
  var isAwaitingResponse = false
  var isInProgress = false
  var isPromptSentHere = false

  var isEmpty: Bool { prompt == nil && response == nil && message == nil }

  var showsResponseFirst: Bool { isInProgress && response?.answersPrompt == false }

  func followed(by instruction: String) -> Conversation {
    var response = response
    response?.answersPrompt = false
    return Conversation(
      prompt: Excerpt(text: instruction), response: response, isAwaitingResponse: true,
      isInProgress: true, isPromptSentHere: true)
  }
}
