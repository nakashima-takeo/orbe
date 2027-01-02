struct Conversation: Equatable, Sendable {
  struct Response: Hashable, Sendable {
    var text: Excerpt
    var answersPrompt = true
  }

  var prompt: Excerpt?
  var response: Response?
  var message: String?
  // 状態が無い会話（休眠中など）でも true になる。
  var isAwaitingResponse = false
  // 状態が無いだけでは true にしない。true にすると、応答が無いまま止まった会話で、前の応答が指示より先に出るため。
  var isInProgress = false
  var isPromptSentHere = false

  var isEmpty: Bool { prompt == nil && response == nil && message == nil }

  var showsResponseFirst: Bool { isInProgress && response?.answersPrompt == false }

  func hasSameExchange(as other: Conversation) -> Bool {
    prompt == other.prompt && response == other.response
  }

  func followed(by instruction: String) -> Conversation {
    var response = response
    response?.answersPrompt = false
    return Conversation(
      prompt: Excerpt(text: instruction), response: response, isAwaitingResponse: true,
      isInProgress: true, isPromptSentHere: true)
  }
}
