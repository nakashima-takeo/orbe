import Foundation

/// 未取得の CLI のモデル候補を取得した結果。
enum HarnessAgentModelProbeOutcome: Equatable, Sendable {
  case available
  case failed(String)
}

/// `Agent` の新規起動・継続。新規起動は同期の 1 バッチで子の作成と記録を確定する。未取得の CLI の明示モデルだけは、
/// DB の一括書き込みの外で候補を取得してから、起動元のターンが続いているときに限り最新の設定で解決し直して確定する。
extension HarnessHub {
  enum AgentExecution {
    case accepted(String)
    /// 明示モデルを照合する候補が未取得（記録せずに戻る）。
    case needsModelProbe(HarnessAgentKind)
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
    let first = try hub.runTool(name: "Agent", session: session) {
      try hub.executeAgent(input, session: session, probe: nil)
    }
    let kind: HarnessAgentKind
    switch first {
    case .accepted(let result):
      return result
    case .needsModelProbe(let probeKind):
      kind = probeKind
    }
    let outcome = await hub.probeAgentModelOptions(kind, session: session)
    guard !hub.closing else { throw HarnessHubError.hubClosed }
    // 取得中にターンが終わった・切り替わった・接続世代が変わったときは、起動も記録もしない。
    guard !Task.isCancelled, session.isActiveConnection(token: token), let originTurn,
      session.turn === originTurn
    else { throw CancellationError() }
    return try hub.runTool(name: "Agent", session: session) {
      switch try hub.executeAgent(input, session: session, probe: outcome) {
      case .accepted(let result):
        return result
      case .needsModelProbe(let retryKind):
        throw Self.reject(
          HarnessMessages.agentExplicitModelOptionsUnavailableError(
            kind: retryKind, requested: input.model ?? "", reason: outcome.failureReason))
      }
    }
  }

  /// 候補の取得を待つ（ターンの終了・中断・停止・接続世代交代で待機を打ち切る）。
  private func probeAgentModelOptions(
    _ kind: HarnessAgentKind, session: HarnessSession
  ) async -> HarnessAgentModelProbeOutcome {
    guard let probe = agentModelOptionsProbe else {
      return .failed(HarnessMessages.listModelsUnavailableError)
    }
    let task = Task { @MainActor in await probe(kind) }
    let id = UUID()
    session.activeAsyncToolCancellers[id] = { task.cancel() }
    defer { session.activeAsyncToolCancellers[id] = nil }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// `probe` は候補の取得を済ませた結果（取得前は `nil`）。
  private func executeAgent(
    _ input: HarnessAgentInput,
    session parent: HarnessSession,
    probe: HarnessAgentModelProbeOutcome?
  ) throws -> AgentExecution {
    if let resumeId = input.resume {
      guard input.role == nil, input.cli == nil, input.model == nil, input.skill == nil else {
        throw Self.reject(HarnessMessages.agentResumeExclusiveError)
      }
      if let group = input.group {
        try groupTracker.assertOpen(parentId: parent.id, name: group)
      }
      return .accepted(try resumeChildAgent(childId: resumeId, input: input, parent: parent))
    }
    guard parent.canSpawnChildByDepth else {
      throw Self.reject(
        HarnessMessages.agentNestingDepthLimitError(maxDepth: HarnessSession.maxNestingDepth))
    }
    // 役割ありのセッションが役割なしの子を作ると、役割の許可（起動できる役割・使えるスキル）を越えられる。
    if let callerRole = parent.roleIdentity, input.role == nil {
      throw HarnessHubError.toolRejected(
        message: HarnessMessages.agentRoleRequiredForRestrictedCallerError(
          callerRole: callerRole.name),
        reason: .roleUnavailable)
    }
    if let group = input.group {
      try groupTracker.assertOpen(parentId: parent.id, name: group)
    }
    let (roleDef, skillDef) = try resolveAgentRoleAndSkill(input, parent: parent)
    switch try resolveAgentTarget(input, role: roleDef, parent: parent, probe: probe) {
    case .launch(let target):
      return .accepted(
        startChildAgent(
          role: roleDef, skill: skillDef, target: target, input: input, parent: parent))
    case .needsModelProbe(let kind):
      return .needsModelProbe(kind)
    }
  }

  private func resolveAgentRoleAndSkill(
    _ input: HarnessAgentInput, parent: HarnessSession
  ) throws -> (HarnessRoleDefinition?, HarnessSkillDefinition?) {
    if let roleName = input.role {
      switch contextProvider.resolveRoleForStart(
        name: roleName, skillName: input.skill, callerRole: parent.roleIdentity)
      {
      case .available(let role, let skill):
        return (role, skill)
      case .roleUnavailable(let reason):
        throw HarnessHubError.toolRejected(message: reason, reason: .roleUnavailable)
      case .skillUnavailable(let reason):
        throw HarnessHubError.toolRejected(message: reason, reason: .roleSkillUnavailable)
      }
    }
    guard let skillName = input.skill else { return (nil, nil) }
    switch contextProvider.resolveSkill(name: skillName, callerRole: parent.roleIdentity) {
    case .available(let skill):
      return (nil, skill)
    case .unavailable(let reason):
      throw HarnessHubError.toolRejected(message: reason, reason: .skillUnavailable)
    }
  }

  private enum AgentTargetDecision {
    case launch(HarnessAgentLaunchTarget)
    case needsModelProbe(HarnessAgentKind)
  }

  /// 役割ありなら役割の実効優先順、役割なしなら全体の優先順を使う。判定材料が無ければ呼び出し元を継承し、
  /// 明示指定は利用枠を評価せずに候補の照合だけを行う。
  private func resolveAgentTarget(
    _ input: HarnessAgentInput,
    role: HarnessRoleDefinition?,
    parent: HarnessSession,
    probe: HarnessAgentModelProbeOutcome?
  ) throws -> AgentTargetDecision {
    let launch = fallbackLaunchContextProvider?()
    var effectiveChain: [HarnessFallbackCandidate] = []
    var roleSpecificChain: [HarnessFallbackCandidate] = []
    if let launch, let role {
      let priority = launch.config.resolveRoleFallbackPriority(
        for: role.name, workspaceId: launch.workspaceId)
      effectiveChain = priority.effectiveChain
      roleSpecificChain = priority.isRoleSpecific ? priority.effectiveChain : []
    } else if let launch {
      effectiveChain =
        launch.config.resolveGlobalFallbackPriority(
          workspaceId: launch.workspaceId
        ).effective
    }
    let request = HarnessAgentLaunchRequest(
      explicitKind: input.cli, explicitModel: input.model, effectiveChain: effectiveChain,
      roleSpecificChain: roleSpecificChain, callerKind: parent.kind,
      callerModel: parent.currentModel,
      lastManualModel: input.cli.flatMap { launch?.config.lastManualModel(for: $0) },
      policy: launch?.policy)
    let resolution = HarnessFallbackResolver.resolveAgentLaunch(
      request,
      modelOptions: { agentModelOptions(for: $0, caller: parent).map(\.value) },
      didProbeModelOptions: probe != nil)
    let now = launch?.policy.now ?? self.now()
    switch resolution {
    case .launch(let target):
      return .launch(target)
    case .needsModelProbe(let kind):
      return .needsModelProbe(kind)
    case .allFallbackCandidatesUnavailable(let chainResolution):
      throw HarnessHubError.toolRejected(
        message: HarnessMessages.fallbackExhaustedChildError(
          role: role?.name, resolution: chainResolution, now: now),
        reason: .fallbackExhausted)
    case .explicitModelInvalid(let kind, let requested, let available):
      throw Self.reject(
        HarnessMessages.agentExplicitModelInvalidError(
          kind: kind, requested: requested, availableModels: available))
    case .explicitModelOptionsUnavailable(let kind, let requested):
      throw Self.reject(
        HarnessMessages.agentExplicitModelOptionsUnavailableError(
          kind: kind, requested: requested, reason: probe?.failureReason))
    case .explicitTargetUnavailable(let evaluation):
      throw Self.reject(HarnessMessages.agentExplicitTargetUnavailableError(evaluation, now: now))
    }
  }

  /// 明示モデルの照合に使う候補（未結線ならこの会話の稼働中セッションだけを見る）。
  private func agentModelOptions(
    for kind: HarnessAgentKind, caller: HarnessSession
  ) -> [HarnessModelCatalogOption] {
    if let provider = agentModelOptionsProvider { return provider(kind, caller) }
    return HarnessModelCatalog.resolveAgentOptions(
      for: kind, caller: caller, hub: self, hubRegistry: nil)
  }

  private func startChildAgent(
    role roleDef: HarnessRoleDefinition?,
    skill skillDef: HarnessSkillDefinition?,
    target: HarnessAgentLaunchTarget,
    input: HarnessAgentInput,
    parent: HarnessSession
  ) -> String {
    let seq = allocateSessionSeq()
    let childId = "s\(seq)"
    let child = HarnessSession(
      config: .init(
        id: childId, seq: seq, kind: target.kind, parent: parent, roleIdentity: roleDef?.identity,
        requestedInitialModel: target.model, requestedInitialModelMode: target.initialModelMode,
        restoredModel: nil, restoredAgentSessionId: nil, restoredEntries: [],
        initialRoleDefinition: roleDef, autoFallbackDisabled: target.autoFallbackDisabled),
      host: self)
    registerSession(child)
    parent.appendCommitted(
      .agentStarted(
        HarnessAgentStartedEntry(
          child: childId,
          childKind: target.kind,
          role: roleDef?.name,
          roleSource: roleDef?.source,
          skill: skillDef?.name,
          group: input.group,
          model: target.model,
          assigned: target.assigned,
          autoFallbackDisabled: target.autoFallbackDisabled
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
      childId: childId, role: roleDef?.name, group: input.group)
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
    try verifyResumableRole(of: child, parent: parent)
    if input.group != nil, parent.waitsFor(.child(child.id)) {
      throw Self.reject(HarnessMessages.childStillWaitingGroupError(childId: child.id))
    }
    parent.appendCommitted(
      .agentResumed(child: child.id, childKind: child.kind, group: input.group)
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

  /// 役割ありの子は呼び出し元の役割から見た現時点の定義で検証する。役割なしの子は呼び出し元も役割なしのときだけ
  /// 継続できる。
  private func verifyResumableRole(of child: HarnessSession, parent: HarnessSession) throws {
    guard let roleIdentity = child.roleIdentity else {
      if let callerRole = parent.roleIdentity {
        throw Self.reject(
          HarnessMessages.rolelessChildUnderRoleError(callerRole: callerRole.name),
          reason: .roleUnavailable)
      }
      return
    }
    switch contextProvider.resolveRoleForResume(roleIdentity, callerRole: parent.roleIdentity) {
    case .available(let definition) where definition.identity == roleIdentity:
      return
    case .available:
      throw Self.reject(
        "役割「\(roleIdentity.name)」（\(roleIdentity.source.rawValue)）の所属層または名称が一致しません。",
        reason: .roleUnavailable
      )
    case .unavailable(let reason):
      throw Self.reject(reason, reason: .roleUnavailable)
    }
  }
}

extension HarnessAgentModelProbeOutcome {
  var failureReason: String? {
    if case .failed(let reason) = self { return reason }
    return nil
  }
}
