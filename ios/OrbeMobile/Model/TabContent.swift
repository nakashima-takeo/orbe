struct Conversation: Equatable, Sendable {
  var prompt: String?
  var response: String?
}

enum TabContent: Equatable, Sendable {
  case conversation(Conversation, screen: String? = nil)
  case screen(String)
}
