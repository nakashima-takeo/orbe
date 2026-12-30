extension HarnessSession {
  struct Config {
    let id: String
    let seq: Int
    let kind: HarnessAgentKind
    let parent: HarnessSession?
    let agentIdentity: HarnessAgentIdentity?
    let requestedInitialModel: String?
    let requestedInitialModelMode: HarnessACPInitialModelMode
    let restoredModel: String?
    let resumedModelMode: HarnessACPInitialModelMode
    let restoredAgentSessionId: String?
    let restoredEntries: [HarnessEntry]
    let effort: HarnessEffortChoice?
    let initialAgentDefinition: HarnessAgentDefinition?
    let autoFallbackDisabled: Bool

    init(
      id: String,
      seq: Int,
      kind: HarnessAgentKind,
      parent: HarnessSession?,
      agentIdentity: HarnessAgentIdentity?,
      requestedInitialModel: String?,
      requestedInitialModelMode: HarnessACPInitialModelMode = .required,
      restoredModel: String?,
      resumedModelMode: HarnessACPInitialModelMode = .fallbackToCurrent,
      restoredAgentSessionId: String?,
      restoredEntries: [HarnessEntry],
      effort: HarnessEffortChoice? = nil,
      initialAgentDefinition: HarnessAgentDefinition?,
      autoFallbackDisabled: Bool = false
    ) {
      self.id = id
      self.seq = seq
      self.kind = kind
      self.parent = parent
      self.agentIdentity = agentIdentity
      self.requestedInitialModel = requestedInitialModel
      self.requestedInitialModelMode = requestedInitialModelMode
      self.restoredModel = restoredModel
      self.resumedModelMode = resumedModelMode
      self.restoredAgentSessionId = restoredAgentSessionId
      self.restoredEntries = restoredEntries
      self.effort = effort
      self.initialAgentDefinition = initialAgentDefinition
      self.autoFallbackDisabled = autoFallbackDisabled
    }
  }
}
