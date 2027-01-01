import Foundation

extension HarnessConversationStore {
  struct SessionSyncItem {
    let id: String
    let seq: Int
    let kind: HarnessAgentKind
    let parentId: String?
    let agent: String?
    let agentSource: HarnessExtensionSource?
    let model: String?
    let effort: String?
    let agentSessionId: String
    let autoFallbackDisabled: Bool
    let startSeq: Int
    let discardsFollowingEntries: Bool
    let newEntries: [HarnessEntry]

    init(
      id: String,
      seq: Int,
      kind: HarnessAgentKind,
      parentId: String?,
      agent: String?,
      agentSource: HarnessExtensionSource?,
      model: String?,
      effort: String? = nil,
      agentSessionId: String,
      autoFallbackDisabled: Bool = false,
      startSeq: Int,
      discardsFollowingEntries: Bool = false,
      newEntries: [HarnessEntry]
    ) {
      self.id = id
      self.seq = seq
      self.kind = kind
      self.parentId = parentId
      self.agent = agent
      self.agentSource = agentSource
      self.model = model
      self.effort = effort
      self.agentSessionId = agentSessionId
      self.autoFallbackDisabled = autoFallbackDisabled
      self.startSeq = startSeq
      self.discardsFollowingEntries = discardsFollowingEntries
      self.newEntries = newEntries
    }
  }

  struct ConversationSyncBatch {
    let conversationId: String
    let cwd: String
    let workspaceId: UUID
    let workspaceRootPath: String
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let clearClosure: Bool
    var approvalPolicy: HarnessApprovalPolicy = .auto
    var origin: HarnessConversationOrigin = .manual
    var nextTurnModel: HarnessNextTurnModel?
    let sessions: [SessionSyncItem]
    var removedSessionIds: Set<String> = []
  }
}
