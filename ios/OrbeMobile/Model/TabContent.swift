struct Conversation: Equatable, Sendable {
  var prompt: String?
  var response: String?
}

enum TabContent: Equatable, Sendable {
  case conversation(Conversation)
  case screen(String)
}
