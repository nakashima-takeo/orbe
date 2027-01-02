enum Verb: String {
  case register, confirm, hello, unregister
  case watchState = "watch_state"
  case getRequest = "get_request"
  case answerRequest = "answer_request"
  case readConversation = "read_conversation"
  case getTabText = "get_tab_text"
  case sendInstruction = "send_instruction"
  case cancelInstruction = "cancel_instruction"
  case markRead = "mark_read"
  case listStartOptions = "list_start_options"
  case listStartSources = "list_start_sources"
  case startConversation = "start_conversation"
  case getStart = "get_start"
  case cancelStart = "cancel_start"
  case dismissStart = "dismiss_start"
  case registerPush = "register_push"

  static let needed: Set<Verb> = [
    .watchState, .getRequest, .answerRequest, .readConversation, .getTabText, .sendInstruction,
    .markRead, .listStartOptions, .startConversation, .registerPush,
  ]

  static let neededToStartFromSources: Set<Verb> = [.listStartSources, .cancelStart]
}
