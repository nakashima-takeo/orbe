import Foundation

extension HarnessEntry {
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: EntryCodingKeys.self)
    try c.encode(entryType, forKey: .type)
    if try encodeSpeechOrTool(to: &c) { return }
    if try encodeSessionOrDelivery(to: &c) { return }
    if try encodeToolAction(to: &c) { return }
    try encodeControlOrBoundary(to: &c)
  }

  private func encodeSpeechOrTool(
    to c: inout KeyedEncodingContainer<EntryCodingKeys>
  ) throws -> Bool {
    switch self {
    case .message(let text), .thought(let text):
      try c.encode(text, forKey: .text)
    case .tool(let entry):
      try c.encode(entry.id, forKey: .id)
      try c.encode(entry.title, forKey: .title)
      try c.encodeIfPresent(entry.kind, forKey: .kind)
      try c.encode(entry.status, forKey: .status)
      try c.encode(entry.content, forKey: .content)
      try c.encode(entry.output, forKey: .output)
    case .toolContent(let id, let title, let content):
      try c.encode(id, forKey: .id)
      try c.encode(title, forKey: .title)
      try c.encode(content, forKey: .content)
    default:
      return false
    }
    return true
  }

  private func encodeSessionOrDelivery(
    to c: inout KeyedEncodingContainer<EntryCodingKeys>
  ) throws -> Bool {
    switch self {
    case .connected(let info):
      try c.encode(info.resumed, forKey: .resumed)
      try c.encode(info.acpAgent, forKey: .acpAgent)
      try c.encode(info.version, forKey: .version)
      try c.encodeIfPresent(info.agent, forKey: .agent)
      try c.encodeIfPresent(info.agentSource, forKey: .agentSource)
      try c.encode(info.systemPromptDelivery, forKey: .systemPromptDelivery)
      try c.encode(info.tools, forKey: .tools)
      try c.encodeIfPresent(info.model, forKey: .model)
      if !info.excludedMCPServers.isEmpty {
        try c.encode(info.excludedMCPServers, forKey: .excludedMCPServers)
      }
    case .released(let exited):
      try c.encode(exited, forKey: .exited)
    case .delivered(let items, let effort):
      try c.encode(items, forKey: .items)
      try effort?.encode(to: &c)
    case .undelivered(let items):
      try c.encode(items, forKey: .items)
    case .contextPosition(let position), .rewound(let position):
      try position.encode(to: &c)
    default:
      return false
    }
    return true
  }

  private func encodeToolAction(
    to c: inout KeyedEncodingContainer<EntryCodingKeys>
  ) throws -> Bool {
    switch self {
    case .skillAccepted(let skill, let args):
      try c.encode(skill, forKey: .skill)
      try c.encodeIfPresent(args, forKey: .args)
    case .agentStarted(let entry):
      try c.encode(entry.child, forKey: .child)
      try c.encode(entry.childKind, forKey: .childKind)
      try c.encodeIfPresent(entry.agent, forKey: .agent)
      try c.encodeIfPresent(entry.agentSource, forKey: .agentSource)
      try c.encodeIfPresent(entry.skill, forKey: .skill)
      try c.encodeIfPresent(entry.group, forKey: .group)
      try c.encodeIfPresent(entry.model, forKey: .model)
      try c.encode(entry.assigned, forKey: .assigned)
      if entry.explicitlySpecified {
        try c.encode(true, forKey: .explicitlySpecified)
      }
      if entry.autoFallbackDisabled {
        try c.encode(true, forKey: .autoFallbackDisabled)
      }
    case .agentResumed(let child, let childKind, let group, let childEntryCount):
      try c.encode(child, forKey: .child)
      try c.encode(childKind, forKey: .childKind)
      try c.encodeIfPresent(group, forKey: .group)
      try c.encodeIfPresent(childEntryCount, forKey: .childEntryCount)
    case .askParentAccepted(let question):
      try c.encode(question, forKey: .question)
    case .askUserAccepted(let question, let questions):
      try c.encode(question, forKey: .question)
      try c.encode(questions, forKey: .questions)
    case .userAnswered(let question, let answers):
      try c.encode(question, forKey: .question)
      try c.encode(answers, forKey: .answers)
    case .toolRejected(let tool, let error, let reason):
      try c.encode(tool, forKey: .tool)
      try c.encode(error, forKey: .error)
      try c.encodeIfPresent(reason, forKey: .reason)
    case .autoApproved(let title):
      try c.encode(title, forKey: .title)
    default:
      return false
    }
    return true
  }

  private func encodeControlOrBoundary(
    to c: inout KeyedEncodingContainer<EntryCodingKeys>
  ) throws {
    switch self {
    case .groupHeld(let group, let waitingFor):
      try c.encode(group, forKey: .group)
      try c.encode(waitingFor, forKey: .waitingFor)
    case .groupDelivered(let group, let children):
      try c.encode(group, forKey: .group)
      try c.encode(children, forKey: .children)
    case .model(let entry):
      try c.encode(entry.result, forKey: .result)
      try c.encodeIfPresent(entry.requested, forKey: .requested)
      try c.encodeIfPresent(entry.current, forKey: .current)
      try c.encode(entry.options, forKey: .options)
      try c.encodeIfPresent(entry.error, forKey: .error)
      try c.encodeIfPresent(entry.trigger, forKey: .trigger)
    case .approvalPolicy(let entry):
      try c.encode(entry.result, forKey: .result)
      try c.encode(entry.policy, forKey: .policy)
      try c.encodeIfPresent(entry.requestedMode, forKey: .requestedMode)
      try c.encodeIfPresent(entry.appliedMode, forKey: .appliedMode)
      try c.encodeIfPresent(entry.error, forKey: .error)
      if entry.appliesOnNextTurn {
        try c.encode(true, forKey: .appliesOnNextTurn)
      }
    case .parentHandoff(let entry):
      try entry.encode(to: &c)
    case .fallbackExhausted(let entry):
      try c.encode(entry.mode, forKey: .mode)
      try c.encode(entry.detail, forKey: .fallbackExhausted)
    case .deadlock(let waitingChildren):
      try c.encode(waitingChildren, forKey: .waitingChildren)
    case .outcome(let outcome):
      try encodeOutcome(outcome, to: &c)
    case .cancelled(let cause, let waits):
      try c.encode(cause, forKey: .cause)
      try c.encode(waits, forKey: .waits)
    default:
      break
    }
  }

  private func encodeOutcome(
    _ outcome: HarnessTurnOutcome,
    to c: inout KeyedEncodingContainer<EntryCodingKeys>
  ) throws {
    switch outcome {
    case .completed(let waits, let reportedTo, let held, let meta):
      try c.encode("completed", forKey: .outcome)
      try c.encode(waits, forKey: .waits)
      try c.encodeIfPresent(reportedTo, forKey: .reportedTo)
      try c.encode(held, forKey: .held)
      try c.encodeIfPresent(meta?.kind, forKey: .kind)
      try c.encodeIfPresent(meta?.model, forKey: .model)
      try c.encodeIfPresent(meta?.effort, forKey: .effort)
      try c.encodeIfPresent(meta?.durationMs, forKey: .durationMs)
    case .cancelled(let cause, let waits):
      try c.encode("cancelled", forKey: .outcome)
      try c.encode(cause, forKey: .cause)
      if !waits.isEmpty { try c.encode(waits, forKey: .waits) }
    case .failed(let reason, let waits, let fallbackExhausted):
      try c.encode("failed", forKey: .outcome)
      try c.encode(reason, forKey: .reason)
      try c.encode(waits, forKey: .waits)
      try c.encodeIfPresent(fallbackExhausted, forKey: .fallbackExhausted)
    }
  }
}
