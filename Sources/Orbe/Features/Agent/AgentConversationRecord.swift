struct AgentConversationRecord: Equatable {
  let title: AgentRecordLookup<String>
  let sentMessages: AgentRecordLookup<SentMessages>

  static let unavailable = AgentConversationRecord(title: .unavailable, sentMessages: .unavailable)
}
