import Foundation

extension HarnessHub {
  func makeToolExposure(
    for session: HarnessSession,
    role: HarnessRoleDefinition?,
    token: UInt64
  ) -> HarnessToolExposure {
    let skill = makeToolHandler(name: "Skill", session: session, token: token) {
      try $0.executeSkill($2, session: $1)
    }
    let agent = makeToolHandler(name: "Agent", session: session, token: token) {
      try $0.executeAgent($2, session: $1)
    }
    let askParent = makeToolHandler(name: "AskParent", session: session, token: token) {
      try $0.executeAskParent($2, session: $1)
    }
    let askUser = makeToolHandler(name: "AskUserQuestion", session: session, token: token) {
      $0.executeAskUser($2, session: $1)
    }

    if session.isRoot {
      return .root(skill: skill, agent: agent, askParent: askParent, askUser: askUser)
    }

    let allowSkill = !(role?.allowedSkills.isEmpty ?? true)
    let allowAgent = !(role?.allowedRoles.isEmpty ?? true)
    return .child(
      skill: allowSkill ? skill : nil,
      agent: allowAgent ? agent : nil,
      askParent: askParent,
      askUser: askUser
    )
  }

  func handlePermission(
    _ request: HarnessACPPermissionRequest,
    for session: HarnessSession
  ) async -> HarnessACPPermissionOutcome {
    // 終端・中断後の `.autoApproved` 記録や `.selected` 返却を防ぐため自動許可より先に評価する。
    guard !closing, session.acceptsTools, !Task.isCancelled else { return .cancelled }
    let merged = session.transcript.mergedToolCall(for: request.toolCall)
    let fallbackTitle = session.transcript.harnessCallTitles[request.toolCall.toolCallId]
    let isSelfTool =
      session.transcript.isHarnessCall(request.toolCall.toolCallId)
      || session.kind.isPermissionOfServer(
        request,
        merged: merged,
        server: HarnessMCPServer.serverName,
        exposedTools: session.currentExposedTools
      )

    let historyTitle = HarnessTranscript.resolvedToolTitle(
      merged: merged, fallbackTitle: fallbackTitle)
    if isSelfTool {
      session.emitEffect(
        session.transcript.markHarnessCall(request.toolCall.toolCallId, merged: merged)
      )
      if let autoOption = request.options.first(where: { $0.kind == .allowOnce }) {
        session.appendCommitted(.autoApproved(title: historyTitle))
        return .selected(optionId: autoOption.optionId)
      }
    }
    let isStricteningFromNever = approvalPolicySwitchTarget.map { $0 != .never } ?? false
    if approvalPolicy == .never, !isStricteningFromNever,
      let autoOption = Self.selectAutoApproveOption(from: request.options)
    {
      session.appendCommitted(.autoApproved(title: historyTitle))
      return .selected(optionId: autoOption.optionId)
    }

    let previewOptions = HarnessTextSanitizer.sanitizePermissionOptions(request.options)
    let previewContent = HarnessTextSanitizer.sanitizePermissionContent(merged.content)
    let previewInput = HarnessTextSanitizer.formatPermissionRawInput(merged.rawInput)
    let inquiry = HarnessPermissionInquiry(
      toolCallId: request.toolCall.toolCallId,
      title: HarnessTranscript.resolvedApprovalTitle(merged: merged, fallbackTitle: fallbackTitle),
      kind: merged.kind, options: previewOptions, content: previewContent.items,
      contentTruncated: previewContent.truncated, rawInput: previewInput.text,
      rawInputTruncated: previewInput.truncated
    )
    return await inquiryQueue.enqueuePermission(
      sessionId: session.id, inquiry: inquiry, historyTitle: historyTitle
    ) { [weak self] in
      guard let self, !self.closing else { return }
      self.notify(.inquiriesChanged)
      self.notify(.sessionsChanged)
    }
  }

  func deliverChildReport(
    child: HarnessSession,
    parent: HarnessSession,
    delivery: HarnessDelivery
  ) {
    switch groupTracker.recordReport(childId: child.id, delivery: delivery) {
    case .notGrouped:
      parent.enqueue(delivery: delivery, answers: .child(child.id), startsTurn: true)
    case .held(let group, let waitingFor):
      parent.appendCommitted(.groupHeld(group: group, waitingFor: waitingFor))
    case .delivered(let group, let children, let reports):
      parent.appendCommitted(.groupDelivered(group: group, children: children))
      for report in reports {
        parent.enqueue(delivery: report.delivery, answers: .child(report.childId), startsTurn: true)
      }
    }
  }

  func closeOpenGroups(for session: HarnessSession) {
    for event in groupTracker.closeOpenGroups(forParent: session.id) {
      switch event.resolution {
      case .held(let waitingFor):
        session.appendCommitted(.groupHeld(group: event.group, waitingFor: waitingFor))
      case .delivered(let children, let reports):
        session.appendCommitted(.groupDelivered(group: event.group, children: children))
        for report in reports {
          session.enqueue(
            delivery: report.delivery,
            answers: .child(report.childId),
            startsTurn: true
          )
        }
      }
    }
  }

  private func makeToolHandler<Input>(
    name: String,
    session: HarnessSession,
    token: UInt64,
    execute: @escaping @MainActor (HarnessHub, HarnessSession, Input) throws -> String
  ) -> (Input) async throws -> String {
    { [weak self, weak session] input in
      try await MainActor.run {
        guard let self, let session, !self.closing else { throw HarnessHubError.hubClosed }
        guard !Task.isCancelled, session.isActiveConnection(token: token) else {
          throw CancellationError()
        }
        return try self.runTool(name: name, session: session) {
          try execute(self, session, input)
        }
      }
    }
  }

  private func runTool(
    name: String,
    session: HarnessSession,
    body: () throws -> String
  ) throws -> String {
    guard !closing else { throw HarnessHubError.hubClosed }
    do {
      guard session.acceptsTools else {
        throw HarnessHubError.toolRejected(
          message: HarnessMessages.interruptedToolError,
          reason: .interrupted
        )
      }
      return try withDatabaseBatch(body)
    } catch {
      if !closing {
        session.appendCommitted(
          .toolRejected(
            tool: name,
            error: HarnessSession.describeError(error),
            reason: Self.extractRejectReason(from: error)
          )
        )
      }
      throw error
    }
  }

  private func executeSkill(_ input: HarnessSkillInput, session: HarnessSession) throws -> String {
    switch contextProvider.resolveSkill(name: input.skill, callerRole: session.roleIdentity) {
    case .unavailable(let reason):
      throw HarnessHubError.toolRejected(message: reason, reason: .skillUnavailable)
    case .available(let skill):
      session.appendCommitted(.skillAccepted(skill: skill.name, args: input.args))
      return HarnessMessages.skillToolResult(skill: skill, args: input.args)
    }
  }

  private func executeAgent(_ input: HarnessAgentInput, session: HarnessSession) throws -> String {
    let hasRole = input.role != nil
    let hasResume = input.resume != nil
    guard hasRole != hasResume else {
      throw Self.reject(HarnessMessages.agentExclusiveRoleResumeError)
    }
    if input.skill != nil, !hasRole {
      throw Self.reject(HarnessMessages.agentSkillRequiresRoleError)
    }
    if let group = input.group {
      try groupTracker.assertOpen(parentId: session.id, name: group)
    }
    if let roleName = input.role {
      return try startChildAgent(roleName: roleName, input: input, parent: session)
    }
    guard let resumeId = input.resume else {
      throw Self.reject(HarnessMessages.agentExclusiveRoleResumeError)
    }
    return try resumeChildAgent(childId: resumeId, input: input, parent: session)
  }

  private struct ResolvedChildTarget {
    let kind: HarnessAgentKind
    let model: String?
    let initialModelMode: HarnessACPInitialModelMode
    let assigned: Bool
  }

  private func startChildAgent(
    roleName: String,
    input: HarnessAgentInput,
    parent: HarnessSession
  ) throws -> String {
    let (roleDef, skillDef) = try resolveStartRole(
      name: roleName,
      skillName: input.skill,
      callerRole: parent.roleIdentity
    )
    let target = resolveChildTarget(role: roleDef, parent: parent)
    let seq = allocateSessionSeq()
    let childId = "s\(seq)"
    let child = HarnessSession(
      config: .init(
        id: childId, seq: seq, kind: target.kind, parent: parent, roleIdentity: roleDef.identity,
        requestedInitialModel: target.model, requestedInitialModelMode: target.initialModelMode,
        restoredModel: nil, restoredAgentSessionId: nil, restoredEntries: [],
        initialRoleDefinition: roleDef),
      host: self)
    registerSession(child)
    parent.appendCommitted(
      .agentStarted(
        HarnessAgentStartedEntry(
          child: childId,
          childKind: target.kind,
          role: roleDef.name,
          roleSource: roleDef.source,
          skill: skillDef?.name,
          group: input.group,
          model: target.model,
          assigned: target.assigned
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
      childId: childId,
      role: roleDef.name,
      group: input.group
    )
  }

  private func resolveStartRole(
    name: String,
    skillName: String?,
    callerRole: HarnessRoleIdentity?
  ) throws -> (HarnessRoleDefinition, HarnessSkillDefinition?) {
    switch contextProvider.resolveRoleForStart(
      name: name,
      skillName: skillName,
      callerRole: callerRole
    ) {
    case .available(let role, let skill):
      return (role, skill)
    case .roleUnavailable(let reason):
      throw HarnessHubError.toolRejected(message: reason, reason: .roleUnavailable)
    case .skillUnavailable(let reason):
      throw HarnessHubError.toolRejected(message: reason, reason: .roleSkillUnavailable)
    }
  }

  private func resolveChildTarget(
    role: HarnessRoleDefinition, parent: HarnessSession
  ) -> ResolvedChildTarget {
    if let assignment = role.assignment {
      return ResolvedChildTarget(
        kind: assignment.kind, model: assignment.model ?? defaultModels[assignment.kind],
        initialModelMode: assignment.model != nil ? .required : .fallbackToCurrent, assigned: true)
    }
    return ResolvedChildTarget(
      kind: parent.kind, model: parent.currentModel, initialModelMode: .fallbackToCurrent,
      assigned: false)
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
    guard let roleIdentity = child.roleIdentity else {
      throw Self.reject("子セッション \(child.id) の役割情報がありません。", reason: .roleUnavailable)
    }
    switch contextProvider.resolveRoleForResume(roleIdentity, callerRole: parent.roleIdentity) {
    case .available(let definition) where definition.identity == roleIdentity:
      break
    case .available:
      throw Self.reject(
        "役割「\(roleIdentity.name)」（\(roleIdentity.source.rawValue)）の所属層または名称が一致しません。",
        reason: .roleUnavailable
      )
    case .unavailable(let reason):
      throw Self.reject(reason, reason: .roleUnavailable)
    }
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

  private func executeAskParent(
    _ input: HarnessAskParentInput,
    session: HarnessSession
  ) throws -> String {
    guard let parent = session.parent else {
      throw HarnessHubError.toolRejected(message: HarnessMessages.rootAskParentError, reason: nil)
    }
    session.appendCommitted(.askParentAccepted(question: input.question))
    session.openWait(.parent)
    let delivery = HarnessMessages.childQuestion(
      childId: session.id,
      role: session.role ?? "",
      question: input.question
    )
    parent.enqueue(delivery: delivery, answers: nil, startsTurn: true)
    notify(.sessionsChanged)
    return HarnessMessages.askParentAcceptedResult()
  }

  private func executeAskUser(_ input: HarnessAskUserInput, session: HarnessSession) -> String {
    let questions = input.questions
    var assignedId = ""
    let onAnswer: ([String]) -> Void = { [weak self, weak session] answers in
      guard let self, let session, !self.closing else { return }
      self.withDatabaseBatch {
        session.appendCommitted(.userAnswered(question: assignedId, answers: answers))
        let delivery = HarnessMessages.userAnswer(
          questionId: assignedId,
          questions: questions,
          answers: answers
        )
        session.enqueue(delivery: delivery, answers: .user(assignedId), startsTurn: true)
      }
    }
    assignedId = inquiryQueue.enqueueQuestion(
      sessionId: session.id,
      questions: questions,
      onAnswer: onAnswer
    )
    session.appendCommitted(.askUserAccepted(question: assignedId, questions: questions))
    session.openWait(.user(assignedId))
    notify(.inquiriesChanged)
    notify(.sessionsChanged)
    return HarnessMessages.askUserAcceptedResult(questionId: assignedId)
  }

  private static func reject(
    _ message: String,
    reason: HarnessToolRejectReason? = nil
  ) -> HarnessHubError {
    .toolRejected(message: message, reason: reason)
  }

  private static func extractRejectReason(from error: Error) -> HarnessToolRejectReason? {
    if case HarnessHubError.toolRejected(_, let reason) = error { return reason }
    return nil
  }
}
