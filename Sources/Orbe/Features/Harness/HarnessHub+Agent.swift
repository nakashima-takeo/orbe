import Foundation

extension HarnessHub {
  enum AgentExecution {
    case accepted(String)
    case needsModelProbe(HarnessAgentKind, HarnessModelProbeCondition)
  }

  static func runAgentTool(
    hub: HarnessHub?,
    session: HarnessSession?,
    token: UInt64,
    input: HarnessAgentInput
  ) async throws -> String {
    guard let hub, let session, !hub.closing else { throw HarnessHubError.hubClosed }
    guard !Task.isCancelled, session.isActiveConnection(token: token) else {
      throw CancellationError()
    }
    let originTurn = session.turn
    var outcome: HarnessModelProbeResult?
    var invalidatedRetries = 0
    while true {
      let decision = try hub.runTool(name: "Agent", session: session) {
        let decision = try hub.executeAgent(input, session: session, probe: outcome)
        if case .needsModelProbe(let kind, _) = decision,
          outcome != nil && outcome != .invalidated
        {
          throw Self.reject(
            HarnessMessages.agentExplicitModelOptionsUnavailableError(
              kind: kind, requested: input.model ?? "", reason: outcome?.failureReason))
        }
        return decision
      }
      switch decision {
      case .accepted(let result):
        return result
      case .needsModelProbe(let kind, let condition):
        let response = await hub.probeAgentModelOptions(
          kind, condition: condition, session: session)
        guard !hub.closing else { throw HarnessHubError.hubClosed }
        guard !Task.isCancelled, session.isActiveConnection(token: token), let originTurn,
          session.turn === originTurn
        else { throw CancellationError() }
        if let response, let current = hub.probeSourceProvider?(response.source.kind) {
          let next = response.launchResult(for: current)
          if next == .invalidated {
            invalidatedRetries += 1
            outcome =
              invalidatedRetries > HarnessFallbackResolver.maxInvalidatedModelProbeRetries
              ? .failed(HarnessMessages.modelProbeCancelled) : .invalidated
          } else {
            outcome = next
          }
        } else {
          outcome = .failed(HarnessMessages.listModelsUnavailableError)
        }
      }
    }
  }

  private func probeAgentModelOptions(
    _ kind: HarnessAgentKind, condition: HarnessModelProbeCondition, session: HarnessSession
  ) async -> HarnessModelProbeResponse? {
    guard let probe = agentModelOptionsProbe else { return nil }
    let task = Task { @MainActor in await probe(kind, condition) }
    let id = UUID()
    session.activeAsyncToolCancellers[id] = { task.cancel() }
    defer { session.activeAsyncToolCancellers[id] = nil }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func executeAgent(
    _ input: HarnessAgentInput,
    session parent: HarnessSession,
    probe: HarnessModelProbeResult?
  ) throws -> AgentExecution {
    if let resumeId = input.resume {
      guard input.agent == nil, input.cli == nil, input.model == nil, input.effort == nil,
        input.skill == nil
      else {
        throw Self.reject(HarnessMessages.agentResumeExclusiveError)
      }
      if let group = input.group {
        try groupTracker.assertOpen(parentId: parent.id, name: group)
      }
      return .accepted(try resumeChildAgent(childId: resumeId, input: input, parent: parent))
    }
    guard input.effort == nil || input.model != nil else {
      throw Self.reject(HarnessMessages.agentEffortNeedsModelError)
    }
    guard parent.canSpawnChildByDepth else {
      throw Self.reject(
        HarnessMessages.agentNestingDepthLimitError(maxDepth: HarnessSession.maxNestingDepth))
    }
    if let group = input.group {
      try groupTracker.assertOpen(parentId: parent.id, name: group)
    }
    let (agentDef, skillDef) = try resolveAgentAndSkill(input)
    switch try resolveAgentTarget(input, parent: parent, probe: probe) {
    case .launch(let target):
      return .accepted(
        startChildAgent(
          agent: agentDef, skill: skillDef, target: target, input: input, parent: parent))
    case .needsModelProbe(let kind, let condition):
      return .needsModelProbe(kind, condition)
    }
  }

  private func resolveAgentAndSkill(
    _ input: HarnessAgentInput
  ) throws -> (HarnessAgentDefinition?, HarnessSkillDefinition?) {
    if let agentName = input.agent {
      switch contextProvider.resolveAgentForStart(name: agentName, skillName: input.skill) {
      case .available(let agent, let skill):
        return (agent, skill)
      case .agentUnavailable(let reason):
        throw HarnessHubError.toolRejected(message: reason, reason: .agentUnavailable)
      case .skillUnavailable(let reason):
        throw HarnessHubError.toolRejected(message: reason, reason: .skillUnavailable)
      }
    }
    guard let skillName = input.skill else { return (nil, nil) }
    switch contextProvider.resolveSkill(name: skillName) {
    case .available(let skill):
      return (nil, skill)
    case .unavailable(let reason):
      throw HarnessHubError.toolRejected(message: reason, reason: .skillUnavailable)
    }
  }

  private enum AgentTargetDecision {
    case launch(HarnessAgentLaunchTarget)
    case needsModelProbe(HarnessAgentKind, HarnessModelProbeCondition)
  }

  private func resolveAgentTarget(
    _ input: HarnessAgentInput,
    parent: HarnessSession,
    probe: HarnessModelProbeResult?
  ) throws -> AgentTargetDecision {
    let launch = fallbackLaunchContext()
    let request = HarnessAgentLaunchRequest(
      explicitKind: input.cli, explicitModel: input.model, explicitEffort: input.effort,
      globalChain: launch?.config.globalFallbackPriority ?? [],
      callerKind: parent.kind, callerModel: parent.currentModel,
      lastManualModel: input.cli.flatMap { launch?.config.lastManualModel(for: $0) },
      policy: launch?.policy)
    let resolution = HarnessFallbackResolver.resolveAgentLaunch(
      request,
      modelOptions: { agentModelOptions(for: $0, caller: parent) },
      effortCandidates: { effortCandidatesProvider?($0, $1) },
      probe: probe)
    switch resolution {
    case .launch(let target):
      return .launch(target)
    case .needsModelProbe(let kind, let condition):
      return .needsModelProbe(kind, condition)
    case .allFallbackCandidatesUnavailable(let evaluations, let explicitOnly, let probeFailure):
      throw Self.reject(
        HarnessMessages.fallbackExhaustedChildError(
          evaluations: evaluations, explicitOnly: explicitOnly,
          probeFailure: probeFailure.map { ($0, probe?.failureReason) },
          now: launch?.policy.now ?? now()),
        reason: .fallbackExhausted)
    case .explicitModelInvalid(let kind, let requested, let available):
      throw Self.reject(
        HarnessMessages.agentExplicitModelInvalidError(
          kind: kind, requested: requested, availableModels: available))
    case .explicitModelOptionsUnavailable(let kind, let requested):
      throw Self.reject(
        HarnessMessages.agentExplicitModelOptionsUnavailableError(
          kind: kind, requested: requested, reason: probe?.failureReason))
    case .explicitEffortUnavailable(let unavailable):
      throw Self.reject(HarnessMessages.agentExplicitEffortUnavailableError(unavailable))
    }
  }

  private func agentModelOptions(
    for kind: HarnessAgentKind, caller: HarnessSession
  ) -> HarnessModelCatalogResolvedOptions {
    if let provider = agentModelOptionsProvider { return provider(kind, caller) }
    return HarnessModelCatalog.resolveAgentOptions(
      for: kind, caller: caller, hub: self, hubRegistry: nil,
      source: probeSourceProvider?(kind)?.inDirectory(cwd))
  }

  private func startChildAgent(
    agent agentDef: HarnessAgentDefinition?,
    skill skillDef: HarnessSkillDefinition?,
    target: HarnessAgentLaunchTarget,
    input: HarnessAgentInput,
    parent: HarnessSession
  ) -> String {
    let seq = allocateSessionSeq()
    let childId = "s\(seq)"
    let child = HarnessSession(
      config: .init(
        id: childId, seq: seq, kind: target.kind, parent: parent, agentIdentity: agentDef?.identity,
        requestedInitialModel: target.model, requestedInitialModelMode: target.initialModelMode,
        restoredModel: nil, restoredAgentSessionId: nil, restoredEntries: [],
        effort: target.effort, initialAgentDefinition: agentDef),
      host: self)
    registerSession(child)
    parent.appendCommitted(
      .agentStarted(
        HarnessAgentStartedEntry(
          child: childId,
          childKind: target.kind,
          agent: agentDef?.name,
          agentSource: agentDef?.source,
          skill: skillDef?.name,
          group: input.group,
          model: target.model,
          assigned: target.assigned,
          explicitlySpecified: target.explicitlySpecified
        )
      )
    )
    parent.openWait(.child(childId))
    if let group = input.group {
      groupTracker.join(parentId: parent.id, name: group, childId: childId)
    }
    child.enqueue(
      delivery: HarnessMessages.childStartPrompt(prompt: input.prompt, skill: skillDef),
      answers: nil,
      startsTurn: true
    )
    notify(.sessionsChanged)
    return HarnessMessages.agentStartedResult(
      childId: childId, agent: agentDef?.name, group: input.group, target: target)
  }

  private func resumeChildAgent(
    childId: String,
    input: HarnessAgentInput,
    parent: HarnessSession
  ) throws -> String {
    guard let child = sessionById[childId], child.parentId == parent.id else {
      throw Self.reject(HarnessMessages.childNotFoundError(childId: childId))
    }
    guard !child.isInitialConnectFailure else {
      throw Self.reject(HarnessMessages.initialConnectFailedChildError(childId: child.id))
    }
    try verifyResumableAgent(of: child)
    if input.group != nil, parent.waitsFor(.child(child.id)) {
      throw Self.reject(HarnessMessages.childStillWaitingGroupError(childId: child.id))
    }
    parent.appendCommitted(
      .agentResumed(
        child: child.id, childKind: child.kind, group: input.group,
        childEntryCount: child.transcript.committed.count)
    )
    parent.openWait(.child(child.id))
    if let group = input.group {
      groupTracker.join(parentId: parent.id, name: group, childId: child.id)
    } else {
      groupTracker.reopenPendingIfGrouped(childId: child.id)
    }
    child.enqueue(
      delivery: HarnessMessages.childResumePrompt(prompt: input.prompt),
      answers: .parent,
      startsTurn: true
    )
    notify(.sessionsChanged)
    return HarnessMessages.agentResumedResult(childId: child.id, group: input.group)
  }

  private func verifyResumableAgent(of child: HarnessSession) throws {
    guard let agentIdentity = child.agentIdentity else { return }
    switch contextProvider.resolveAgentForResume(agentIdentity) {
    case .available(let definition) where definition.identity == agentIdentity:
      return
    case .available:
      throw Self.reject(
        "エージェント「\(agentIdentity.name)」（\(agentIdentity.source.rawValue)）の所属層または名称が一致しません。",
        reason: .agentUnavailable
      )
    case .unavailable(let reason):
      throw Self.reject(reason, reason: .agentUnavailable)
    }
  }
}
