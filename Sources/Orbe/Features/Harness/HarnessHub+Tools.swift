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
    let agent: HarnessToolExposure.AgentHandler = { [weak self, weak session] input in
      try await Self.runAgentTool(hub: self, session: session, token: token, input: input)
    }
    let askParent = makeToolHandler(name: "AskParent", session: session, token: token) {
      try $0.executeAskParent($2, session: $1)
    }
    let askUser = makeToolHandler(name: "AskUserQuestion", session: session, token: token) {
      $0.executeAskUser($2, session: $1)
    }
    let listModels = makeAsyncToolHandler(session: session, token: token) {
      try await $0.executeListModels($1)
    }

    if session.isRoot {
      return .root(
        skill: skill, agent: agent, listModels: listModels, askParent: askParent, askUser: askUser)
    }

    // 役割なしの子は役割による制限を受けない。`Agent` は深さの上限に達したセッションへ公開しない。
    let allowSkill = role.map { !$0.allowedSkills.isEmpty } ?? true
    let allowAgent =
      session.canSpawnChildByDepth && (role.map { !$0.allowedRoles.isEmpty } ?? true)
    return .child(
      skill: allowSkill ? skill : nil,
      agent: allowAgent ? (agent, listModels) : nil,
      askParent: askParent,
      askUser: askUser
    )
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

  private func executeListModels(_ input: HarnessListModelsInput) async throws -> String {
    guard let provider = listModelsProvider else {
      throw Self.reject(HarnessMessages.listModelsUnavailableError)
    }
    return try await provider(input)
  }

  /// 同期ツールの実行口。DB の一括書き込みの中で実行し、拒否は `.toolRejected` として記録する。
  func runTool<Result>(
    name: String,
    session: HarnessSession,
    body: () throws -> Result
  ) throws -> Result {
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
      role: session.role,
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

  static func reject(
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
