import Foundation

extension HarnessAgentKind: Codable {}

extension HarnessSystemPromptDelivery: Codable {
  init(from decoder: Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    switch raw {
    case "standard": self = .standard
    case "antigravity_meta": self = .antigravityMeta
    default:
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "unknown delivery: \(raw)")
      )
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .standard: try container.encode("standard")
    case .antigravityMeta: try container.encode("antigravity_meta")
    }
  }
}

extension HarnessACPToolContent: Codable {
  private enum CodingKeys: String, CodingKey {
    case type, text, path, oldText, newText
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    switch try c.decode(String.self, forKey: .type) {
    case "text":
      self = .text(try c.decode(String.self, forKey: .text))
    case "diff":
      self = .diff(
        path: try c.decode(String.self, forKey: .path),
        oldText: try c.decodeIfPresent(String.self, forKey: .oldText),
        newText: try c.decode(String.self, forKey: .newText)
      )
    case let other:
      throw DecodingError.dataCorruptedError(
        forKey: .type, in: c, debugDescription: "unknown tool content type: \(other)"
      )
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .text(let text):
      try c.encode("text", forKey: .type)
      try c.encode(text, forKey: .text)
    case .diff(let path, let oldText, let newText):
      try c.encode("diff", forKey: .type)
      try c.encode(path, forKey: .path)
      try c.encodeIfPresent(oldText, forKey: .oldText)
      try c.encode(newText, forKey: .newText)
    }
  }
}

extension HarnessWait: Codable {
  private enum CodingKeys: String, CodingKey { case kind, id }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    switch try c.decode(String.self, forKey: .kind) {
    case "child":
      self = .child(try c.decode(String.self, forKey: .id))
    case "parent":
      self = .parent
    case "user":
      self = .user(try c.decode(String.self, forKey: .id))
    case let other:
      throw DecodingError.dataCorruptedError(
        forKey: .kind, in: c, debugDescription: "unknown wait kind: \(other)"
      )
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .child(let id):
      try c.encode("child", forKey: .kind)
      try c.encode(id, forKey: .id)
    case .parent:
      try c.encode("parent", forKey: .kind)
    case .user(let id):
      try c.encode("user", forKey: .kind)
      try c.encode(id, forKey: .id)
    }
  }
}

extension HarnessGroupWaitingFor: Codable {
  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let text = try? container.decode(String.self) {
      guard text == "turn-end" else {
        throw DecodingError.dataCorruptedError(
          in: container, debugDescription: "unknown waitingFor: \(text)"
        )
      }
      self = .turnEnd
      return
    }
    self = .sessions(try container.decode([String].self))
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .turnEnd: try container.encode("turn-end")
    case .sessions(let ids): try container.encode(ids)
    }
  }
}

extension HarnessEntry: Codable {
  enum EntryCodingKeys: String, CodingKey {
    case type, text, id, title, kind, status, content, output
    case resumed, acpAgent, version, agent, agentSource, systemPromptDelivery, tools
    case model, exited, items
    case fromKind, fromModel, toKind, toModel, recentTurnCount
    case changedFiles, totalChangedFileCount, resumableChildren, totalResumableChildCount
    case skill, args, child, childKind, group, assigned
    case question, questions, answers, tool, error, reason
    case waitingFor, waitingChildren, children, result, requested, current, options
    case policy, requestedMode, appliedMode, appliesOnNextTurn
    case outcome, waits, reportedTo, held, cause, durationMs, effort
    case trigger, reasonPoolLabel, reasonThresholdPercent, reasonResetAtMs, recoveredFromWait
    case candidateRank, mode, fallbackExhausted, explicitlySpecified, autoFallbackDisabled
    case excludedMCPServers
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: EntryCodingKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    if let entry = try Self.decodeSpeechOrTool(type, from: c) {
      self = entry
      return
    }
    if let entry = try Self.decodeSessionOrDelivery(type, from: c) {
      self = entry
      return
    }
    if let entry = try Self.decodeToolAction(type, from: c) {
      self = entry
      return
    }
    if let entry = try Self.decodeControlOrBoundary(type, from: c) {
      self = entry
      return
    }
    throw DecodingError.dataCorruptedError(
      forKey: .type, in: c, debugDescription: "unknown entry type: \(type)"
    )
  }

  private static func decodeSpeechOrTool(
    _ type: String,
    from c: KeyedDecodingContainer<EntryCodingKeys>
  ) throws -> HarnessEntry? {
    switch type {
    case "message":
      return .message(text: try c.decode(String.self, forKey: .text))
    case "thought":
      return .thought(text: try c.decode(String.self, forKey: .text))
    case "tool":
      return .tool(
        HarnessToolEntry(
          id: try c.decode(String.self, forKey: .id),
          title: try c.decode(String.self, forKey: .title),
          kind: try c.decodeIfPresent(String.self, forKey: .kind),
          status: try c.decode(HarnessToolEntryStatus.self, forKey: .status),
          content: try c.decode([HarnessACPToolContent].self, forKey: .content),
          output: try c.decode(String.self, forKey: .output)
        )
      )
    case "tool-content":
      return .toolContent(
        id: try c.decode(String.self, forKey: .id),
        title: try c.decode(String.self, forKey: .title),
        content: try c.decode([HarnessACPToolContent].self, forKey: .content)
      )
    default:
      return nil
    }
  }

  private static func decodeSessionOrDelivery(
    _ type: String,
    from c: KeyedDecodingContainer<EntryCodingKeys>
  ) throws -> HarnessEntry? {
    switch type {
    case "connected":
      let entry = HarnessConnectedEntry(
        resumed: try c.decode(Bool.self, forKey: .resumed),
        acpAgent: try c.decode(String.self, forKey: .acpAgent),
        version: try c.decode(String.self, forKey: .version),
        agent: try c.decodeIfPresent(String.self, forKey: .agent),
        agentSource: try c.decodeIfPresent(HarnessExtensionSource.self, forKey: .agentSource),
        systemPromptDelivery: try c.decode(
          HarnessSystemPromptDelivery.self, forKey: .systemPromptDelivery),
        tools: try c.decode([String].self, forKey: .tools),
        model: try c.decodeIfPresent(String.self, forKey: .model),
        excludedMCPServers: try c.decodeIfPresent(
          [HarnessExcludedMCPServer].self, forKey: .excludedMCPServers) ?? []
      )
      guard entry.excludedMCPServers.allSatisfy({ !$0.name.isEmpty }) else {
        throw DecodingError.dataCorruptedError(
          forKey: .excludedMCPServers, in: c, debugDescription: "empty excluded MCP server name")
      }
      return .connected(entry)
    case "released":
      return .released(exited: try c.decode(Bool.self, forKey: .exited))
    case "delivered":
      return .delivered(items: try c.decode([HarnessDeliveredItem].self, forKey: .items))
    case "undelivered":
      return .undelivered(items: try c.decode([HarnessDelivery].self, forKey: .items))
    default:
      return nil
    }
  }

  private static func decodeToolAction(
    _ type: String,
    from c: KeyedDecodingContainer<EntryCodingKeys>
  ) throws -> HarnessEntry? {
    switch type {
    case "skill-accepted":
      return .skillAccepted(
        skill: try c.decode(String.self, forKey: .skill),
        args: try c.decodeIfPresent(String.self, forKey: .args)
      )
    case "agent-started":
      let agent = try c.decodeIfPresent(String.self, forKey: .agent)
      let agentSource = try c.decodeIfPresent(HarnessExtensionSource.self, forKey: .agentSource)
      let hasAgent = agent.map { !$0.isEmpty } ?? false
      guard hasAgent ? agentSource != nil : agent == nil && agentSource == nil else {
        throw DecodingError.dataCorruptedError(
          forKey: .agent, in: c,
          debugDescription: "agent-started の agent と agentSource は両方あるか両方無い必要があります。")
      }
      return .agentStarted(
        HarnessAgentStartedEntry(
          child: try c.decode(String.self, forKey: .child),
          childKind: try c.decode(HarnessAgentKind.self, forKey: .childKind),
          agent: agent,
          agentSource: agentSource,
          skill: try c.decodeIfPresent(String.self, forKey: .skill),
          group: try c.decodeIfPresent(String.self, forKey: .group),
          model: try c.decodeIfPresent(String.self, forKey: .model),
          assigned: try c.decode(Bool.self, forKey: .assigned),
          explicitlySpecified: try c.decodeIfPresent(Bool.self, forKey: .explicitlySpecified)
            ?? false,
          autoFallbackDisabled: try c.decodeIfPresent(Bool.self, forKey: .autoFallbackDisabled)
            ?? false
        )
      )
    case "agent-resumed":
      return .agentResumed(
        child: try c.decode(String.self, forKey: .child),
        childKind: try c.decode(HarnessAgentKind.self, forKey: .childKind),
        group: try c.decodeIfPresent(String.self, forKey: .group)
      )
    case "ask-parent-accepted":
      return .askParentAccepted(question: try c.decode(String.self, forKey: .question))
    case "ask-user-accepted":
      return .askUserAccepted(
        question: try c.decode(String.self, forKey: .question),
        questions: try c.decode([HarnessUserQuestion].self, forKey: .questions)
      )
    case "user-answered":
      return .userAnswered(
        question: try c.decode(String.self, forKey: .question),
        answers: try c.decode([String].self, forKey: .answers)
      )
    case "tool-rejected":
      return .toolRejected(
        tool: try c.decode(String.self, forKey: .tool),
        error: try c.decode(String.self, forKey: .error),
        reason: try c.decodeIfPresent(HarnessToolRejectReason.self, forKey: .reason)
      )
    case "auto-approved":
      return .autoApproved(title: try c.decode(String.self, forKey: .title))
    default:
      return nil
    }
  }

  private static func decodeControlOrBoundary(
    _ type: String,
    from c: KeyedDecodingContainer<EntryCodingKeys>
  ) throws -> HarnessEntry? {
    switch type {
    case "group-held":
      return .groupHeld(
        group: try c.decode(String.self, forKey: .group),
        waitingFor: try c.decode(HarnessGroupWaitingFor.self, forKey: .waitingFor)
      )
    case "group-delivered":
      return .groupDelivered(
        group: try c.decode(String.self, forKey: .group),
        children: try c.decode([String].self, forKey: .children)
      )
    case "model":
      return .model(
        HarnessModelEntry(
          result: try c.decode(HarnessModelEventResult.self, forKey: .result),
          requested: try c.decodeIfPresent(String.self, forKey: .requested),
          current: try c.decodeIfPresent(String.self, forKey: .current),
          options: try c.decode([HarnessACPSelectOption].self, forKey: .options),
          error: try c.decodeIfPresent(String.self, forKey: .error),
          trigger: try c.decodeIfPresent(HarnessHandoffTrigger.self, forKey: .trigger)
        )
      )
    case "approval-policy":
      return .approvalPolicy(
        HarnessApprovalPolicyEntry(
          result: try c.decode(HarnessApprovalPolicyEventResult.self, forKey: .result),
          policy: try c.decode(HarnessApprovalPolicy.self, forKey: .policy),
          requestedMode: try c.decodeIfPresent(String.self, forKey: .requestedMode),
          appliedMode: try c.decodeIfPresent(String.self, forKey: .appliedMode),
          error: try c.decodeIfPresent(String.self, forKey: .error),
          appliesOnNextTurn: try c.decodeIfPresent(Bool.self, forKey: .appliesOnNextTurn) ?? false
        )
      )
    case "parent-handoff":
      return .parentHandoff(try HarnessParentHandoffEntry.decode(from: c))
    case "fallback-exhausted":
      return .fallbackExhausted(
        HarnessFallbackExhaustedEntry(
          mode: try c.decode(HarnessFallbackExhaustedEntry.Mode.self, forKey: .mode),
          detail: try c.decode(HarnessFallbackExhaustedDetail.self, forKey: .fallbackExhausted)))
    case "deadlock":
      return .deadlock(
        waitingChildren: try c.decode([String].self, forKey: .waitingChildren)
      )
    case "outcome":
      return .outcome(try decodeOutcome(from: c))
    case "cancelled":
      return .cancelled(
        cause: try c.decode(HarnessCancelCause.self, forKey: .cause),
        waits: try c.decode([HarnessWait].self, forKey: .waits)
      )
    default:
      return nil
    }
  }

  private static func decodeOutcome(
    from c: KeyedDecodingContainer<EntryCodingKeys>
  ) throws -> HarnessTurnOutcome {
    switch try c.decode(String.self, forKey: .outcome) {
    case "completed":
      let durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
      if let durationMs, durationMs < 0 {
        throw DecodingError.dataCorruptedError(
          forKey: .durationMs, in: c, debugDescription: "negative durationMs: \(durationMs)"
        )
      }
      let meta = HarnessTurnMeta(
        kind: try c.decodeIfPresent(HarnessAgentKind.self, forKey: .kind),
        model: try c.decodeIfPresent(String.self, forKey: .model),
        effort: try c.decodeIfPresent(String.self, forKey: .effort),
        durationMs: durationMs
      )
      return .completed(
        waits: try c.decode([HarnessWait].self, forKey: .waits),
        reportedTo: try c.decodeIfPresent(String.self, forKey: .reportedTo),
        held: try c.decode(Bool.self, forKey: .held),
        meta: meta
      )
    case "cancelled":
      return .cancelled(cause: try c.decode(HarnessCancelCause.self, forKey: .cause))
    case "failed":
      return .failed(
        reason: try c.decode(String.self, forKey: .reason),
        waits: try c.decode([HarnessWait].self, forKey: .waits),
        fallbackExhausted: try c.decodeIfPresent(
          HarnessFallbackExhaustedDetail.self, forKey: .fallbackExhausted)
      )
    case let other:
      throw DecodingError.dataCorruptedError(
        forKey: .outcome, in: c, debugDescription: "unknown outcome: \(other)"
      )
    }
  }
}
