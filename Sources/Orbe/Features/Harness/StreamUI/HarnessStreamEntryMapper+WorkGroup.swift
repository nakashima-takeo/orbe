import Foundation

extension HarnessStreamEntryMapper {
  enum RawWorkStepKey: Equatable {
    case tool(String)
    case thought
    case entry(Int)
    case entrySub(Int, Int)
  }

  struct RawWorkStep: Equatable {
    let key: RawWorkStepKey
    let category: HarnessWorkStep.Category
    let log: HarnessStreamLogItem
    let isAuxiliary: Bool
    let isFailed: Bool
    var delegatedAgent: String?

    var startSubIndex: Int? {
      if case .entrySub(_, let subIndex) = key { return subIndex }
      return nil
    }
  }

  struct OpenWorkRun: Equatable {
    let startEntryIndex: Int
    let startSubIndex: Int?
    private(set) var rawSteps: [RawWorkStep] = []
    private(set) var hasPrimaryStep = false

    init(startEntryIndex: Int, startSubIndex: Int? = nil) {
      self.startEntryIndex = startEntryIndex
      self.startSubIndex = startSubIndex
    }

    var groupId: String {
      if let startSubIndex { return "wg-\(startEntryIndex)-\(startSubIndex)" }
      return "wg-\(startEntryIndex)"
    }

    mutating func append(_ step: RawWorkStep) {
      rawSteps.append(step)
      if !step.isAuxiliary { hasPrimaryStep = true }
    }
  }

  struct PendingProjection: Equatable {
    let messageBlocks: [[HarnessMarkdownBlock]]

    static let empty = PendingProjection(messageBlocks: [])
  }

  static func orphanToolContentStep(
    toolId: String,
    title: String,
    content: [HarnessACPToolContent],
    at index: Int,
    context: Context
  ) -> RawWorkStep {
    let log = mapOrphanToolContent(
      logId: "c-\(index)", toolId: toolId, title: title, content: content, context: context)
    return RawWorkStep(
      key: .entry(index), category: toolCategory(of: log), log: log,
      isAuxiliary: false, isFailed: false)
  }

  static func skillStep(skill: String, args: String?, at index: Int) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .skill,
      log: mapSkillAccepted(id: "c-\(index)", skill: skill, args: args),
      isAuxiliary: false, isFailed: false)
  }

  static func autoApprovedStep(title: String, at index: Int) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .autoApproved,
      log: mapAutoApproved(id: "c-\(index)", title: title),
      isAuxiliary: true, isFailed: false)
  }

  static func agentStartedStep(
    info: HarnessAgentStartedEntry,
    cursor: EntryCursor,
    context: Context
  ) -> RawWorkStep {
    let log = mapAgentStarted(info: info, cursor: cursor, context: context)
    let agent = HarnessTextSanitizer.sanitizeOptionalTitle(info.agent) ?? info.child
    return RawWorkStep(
      key: .entry(cursor.index), category: .delegate, log: log,
      isAuxiliary: false, isFailed: false, delegatedAgent: agent)
  }

  static func agentResumedStep(
    child: String,
    childKind: HarnessAgentKind,
    group: String?,
    cursor: EntryCursor,
    context: Context
  ) -> RawWorkStep {
    let log = mapAgentResumed(
      child: child, childKind: childKind, group: group, cursor: cursor, context: context)
    let agent = context.sessionsById[child]?.agent ?? child
    return RawWorkStep(
      key: .entry(cursor.index), category: .delegate, log: log,
      isAuxiliary: false, isFailed: false, delegatedAgent: agent)
  }

  static func askParentStep(question: String, at index: Int) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .question,
      log: mapAskParentAccepted(id: "c-\(index)", question: question),
      isAuxiliary: false, isFailed: false)
  }

  static func askUserStep(
    questionId: String,
    questions: [HarnessUserQuestion],
    at index: Int
  ) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .question,
      log: mapAskUserAccepted(id: "c-\(index)", questionId: questionId, questions: questions),
      isAuxiliary: false, isFailed: false)
  }

  static func userAnsweredStep(
    questionId: String,
    answers: [String],
    at index: Int
  ) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .answer,
      log: mapUserAnswered(id: "c-\(index)", questionId: questionId, answers: answers),
      isAuxiliary: false, isFailed: false)
  }

  static func groupHeldStep(
    group: String,
    waitingFor: HarnessGroupWaitingFor,
    at index: Int
  ) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .group,
      log: mapGroupHeld(id: "c-\(index)", group: group, waitingFor: waitingFor),
      isAuxiliary: false, isFailed: false)
  }

  static func groupDeliveredStep(
    group: String,
    children: [String],
    at index: Int,
    context: Context
  ) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .group,
      log: mapGroupDelivered(id: "c-\(index)", group: group, children: children, context: context),
      isAuxiliary: false, isFailed: false)
  }

  @MainActor
  static func mapPending(
    _ pendingEntries: [HarnessPendingEntry],
    markdownBlocks: (String) -> [HarnessMarkdownBlock]
  ) -> PendingProjection {
    var messageBlocks: [[HarnessMarkdownBlock]] = []
    for entry in pendingEntries {
      guard case .message(let text) = entry else { continue }
      messageBlocks.append(markdownBlocks(text))
    }
    return PendingProjection(messageBlocks: messageBlocks)
  }

  static func composeDisplayedItems(
    committed: CommittedProjection,
    pending: PendingProjection
  ) -> (items: [HarnessStreamItem], streamingMessageItemId: String?) {
    guard !pending.messageBlocks.isEmpty else { return (committed.items, nil) }
    var items = committed.items
    var streamingMessageItemId: String?
    let turnIndex = committed.lastTurnIndex
    for (ordinal, blocks) in pending.messageBlocks.enumerated() {
      let id = "p-message-\(ordinal)"
      items.append(
        HarnessStreamItem(
          id: id, turnIndex: turnIndex, isTurnAnchor: false,
          kind: .assistantMessage(blocks: blocks, copySource: nil)))
      streamingMessageItemId = id
    }
    return (items, streamingMessageItemId)
  }

  static func makeWorkGroup(
    id: String, rawSteps: [RawWorkStep], previousBodies: [String: HarnessStreamLogItem.Body]
  ) -> HarnessWorkGroup {
    var toolOccurrences: [String: Int] = [:]
    var thoughtOrdinal = 0
    var seenAgents: Set<String> = []
    var delegatedAgents: [String] = []
    let steps = rawSteps.map { raw in
      let stepId: String
      switch raw.key {
      case .tool(let toolId):
        let occurrence = toolOccurrences[toolId, default: 0] + 1
        toolOccurrences[toolId] = occurrence
        stepId = occurrence == 1 ? "\(id)-tool-\(toolId)" : "\(id)-tool-\(toolId)#\(occurrence)"
      case .thought:
        stepId = "\(id)-thought-\(thoughtOrdinal)"
        thoughtOrdinal += 1
      case .entry(let entryIndex):
        stepId = "\(id)-c-\(entryIndex)"
      case .entrySub(let entryIndex, let subIndex):
        stepId = "\(id)-c-\(entryIndex)-\(subIndex)"
      }
      if let agent = raw.delegatedAgent, !agent.isEmpty, seenAgents.insert(agent).inserted {
        delegatedAgents.append(agent)
      }
      return HarnessWorkStep(
        id: stepId, category: raw.category,
        log: raw.log.identified(by: stepId, previous: previousBodies[stepId]),
        isAuxiliary: raw.isAuxiliary, isFailed: raw.isFailed)
    }
    return HarnessWorkGroup(id: id, steps: steps, delegatedAgents: delegatedAgents)
  }

  static func toolStep(
    _ tool: HarnessToolEntry,
    logId: String,
    context: Context
  ) -> RawWorkStep {
    let log = mapToolLog(id: logId, tool: tool, context: context)
    return RawWorkStep(
      key: .tool(tool.id), category: toolCategory(of: log), log: log, isAuxiliary: false,
      isFailed: tool.status == .failed)
  }

  @MainActor
  static func thoughtStep(text: String, logId: String) -> RawWorkStep {
    var body = BodyBuilder()
    body.appendProse(text)
    let excerpt = HarnessTranscript.extractThoughtExcerpt(from: text) ?? ""
    let log = makeLog(
      id: logId, dot: .chevron, verb: HarnessWorkStep.Category.thought.label,
      main: .raw(excerpt), bodyBlocks: body.build())
    return RawWorkStep(
      key: .thought, category: .thought, log: log, isAuxiliary: false, isFailed: false)
  }

  private static func toolCategory(of log: HarnessStreamLogItem) -> HarnessWorkStep.Category {
    guard case .raw(let verb) = log.verb else { return .tool }
    switch verb {
    case "Read": return .read
    case "Edit": return .edit
    case "Bash": return .execute
    case "Search": return .search
    case "Fetch": return .fetch
    default: return .tool
    }
  }
}

extension HarnessStreamEntryMapper {
  static func removedFocusTargets(
    previous: [HarnessStreamItem],
    next: [HarnessStreamItem],
    isExpanded: (String) -> Bool
  ) -> HarnessStreamFocusRemoval {
    guard !previous.isEmpty else { return .none }
    var nextKinds: [String: HarnessStreamItem.Kind] = [:]
    nextKinds.reserveCapacity(next.count)
    for item in next { nextKinds[item.id] = item.kind }
    var itemIds: Set<String> = []
    var removed = RemovedExpansions()
    for item in previous {
      switch (item.kind, nextKinds[item.id]) {
      case (.log(let log), .log(let nextLog)?):
        if isExpanded(log.id), log.isExpandable {
          removed.collect(log, next: nextLog, expansionId: log.id)
        }
      case (.workGroup(let group), .workGroup(let nextGroup)?):
        if isExpanded(group.id), group.isExpandable {
          removed.collect(group, next: nextGroup, isExpanded: isExpanded)
        }
      case (.userTurn, .userTurn?), (.assistantMessage, .assistantMessage?),
        (.turnMeta, .turnMeta?), (.parentHandoff, .parentHandoff?):
        continue
      default:
        itemIds.insert(item.id)
      }
    }
    let removal = HarnessStreamFocusRemoval.targets(
      itemIds: itemIds, expandedIds: removed.ids, logParts: removed.parts)
    return removal.isEmpty ? .none : removal
  }

  private struct RemovedExpansions {
    var ids: Set<String> = []
    var parts: [String: Set<HarnessStreamFocusScope.LogPart>] = [:]

    mutating func collect(
      _ group: HarnessWorkGroup, next: HarnessWorkGroup, isExpanded: (String) -> Bool
    ) {
      guard next.isExpandable, group.usesSingleStepDirectBody == next.usesSingleStepDirectBody
      else {
        ids.insert(group.id)
        return
      }
      if group.usesSingleStepDirectBody {
        guard let step = group.steps.first, let nextStep = next.steps.first,
          step.id == nextStep.id
        else {
          ids.insert(group.id)
          return
        }
        collect(step.log, next: nextStep.log, expansionId: group.id)
        return
      }
      var nextLogs: [String: HarnessStreamLogItem] = [:]
      for step in next.steps { nextLogs[step.id] = step.log }
      for step in group.steps where isExpanded(step.id) && step.log.isExpandable {
        collect(step.log, next: nextLogs[step.id], expansionId: step.id)
      }
    }

    mutating func collect(
      _ log: HarnessStreamLogItem, next: HarnessStreamLogItem?, expansionId: String
    ) {
      guard let next, next.isExpandable else {
        ids.insert(expansionId)
        return
      }
      let removed = log.body.removedFocusParts(next: next.body)
      if !removed.isEmpty { parts[expansionId] = removed }
    }
  }
}
