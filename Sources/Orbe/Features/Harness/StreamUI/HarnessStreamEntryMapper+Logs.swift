import Foundation

extension HarnessStreamEntryMapper {
  static func mapDeliveredElement(
    entryIndex: Int,
    subIndex: Int,
    item: HarnessDeliveredItem,
    context: Context
  ) -> MappedElement {
    let id = "c-\(entryIndex)-\(subIndex)"
    switch item.kind {
    case .human:
      return .piece(
        MappedPiece(
          id: id, isTurnAnchor: context.isRootSession,
          kind: .userTurn(skill: nil, text: item.shown)))
    case .skill:
      let parsed = parseSkillTurn(summary: item.summary, shown: item.shown)
      return .piece(
        MappedPiece(
          id: id, isTurnAnchor: context.isRootSession,
          kind: .userTurn(skill: parsed.skill, text: parsed.text)))
    case .fromParent:
      return .piece(
        MappedPiece(
          id: id, isTurnAnchor: !context.isRootSession,
          kind: .userTurn(skill: nil, text: item.shown)))
    case .childDone:
      return mapChildDoneElement(
        id: id, entryIndex: entryIndex, subIndex: subIndex, item: item, context: context)
    case .childFailed:
      let childId = matchedSessionId(from: item.summary, in: context.sessionsById)
      return .piece(
        .log(
          makeDeliveredLog(
            id: id, item: item,
            meta: DeliveredLogMeta(
              dot: .failure, verb: .key(.harnessLogVerbFailed), openSessionId: childId))))
    case .childQuestion:
      return mapChildQuestionElement(
        id: id, entryIndex: entryIndex, subIndex: subIndex, item: item, context: context)
    case .userAnswer:
      let log = makeDeliveredLog(
        id: id, item: item,
        meta: DeliveredLogMeta(dot: .done, verb: .key(.harnessLogVerbAnswer)))
      return .workStep(
        RawWorkStep(
          key: .entrySub(entryIndex, subIndex), category: .answer, log: log,
          isAuxiliary: false, isFailed: false))
    case .notice:
      return .piece(
        .log(
          makeDeliveredLog(
            id: id, item: item,
            meta: DeliveredLogMeta(dot: .warning, verb: .key(.harnessLogVerbNotice)))))
    }
  }

  private static func mapChildDoneElement(
    id: String,
    entryIndex: Int,
    subIndex: Int,
    item: HarnessDeliveredItem,
    context: Context
  ) -> MappedElement {
    let childId = matchedSessionId(from: item.summary, in: context.sessionsById)
    let summary = childId.flatMap { context.sessionsById[$0] }
    let log = makeDeliveredLog(
      id: id, item: item,
      meta: DeliveredLogMeta(
        dot: .done, verb: .key(.harnessLogVerbReport), openSessionId: childId))
    return .workStep(
      RawWorkStep(
        key: .entrySub(entryIndex, subIndex), category: .report, log: log,
        isAuxiliary: false, isFailed: false, delegatedAgent: summary?.agent ?? childId))
  }

  private static func mapChildQuestionElement(
    id: String,
    entryIndex: Int,
    subIndex: Int,
    item: HarnessDeliveredItem,
    context: Context
  ) -> MappedElement {
    let childId = matchedSessionId(from: item.summary, in: context.sessionsById)
    let summary = childId.flatMap { context.sessionsById[$0] }
    let log = makeDeliveredLog(
      id: id, item: item,
      meta: DeliveredLogMeta(dot: .done, verb: .raw("AskParent"), openSessionId: childId))
    return .workStep(
      RawWorkStep(
        key: .entrySub(entryIndex, subIndex), category: .question, log: log,
        isAuxiliary: false, isFailed: false, delegatedAgent: summary?.agent ?? childId))
  }

  private struct DeliveredLogMeta {
    let dot: HarnessStreamLogItem.DotKind
    let verb: HarnessDisplayText
    var openSessionId: String?
  }

  private static func makeDeliveredLog(
    id: String,
    item: HarnessDeliveredItem,
    meta: DeliveredLogMeta
  ) -> HarnessStreamLogItem {
    let safeSummary = HarnessTextSanitizer.sanitizeTitle(item.summary)
    var body = BodyBuilder()
    body.appendDeliveryBody(kind: item.kind, text: item.shown)
    return makeLog(
      id: id, dot: meta.dot, verb: meta.verb, main: .raw(safeSummary),
      openSessionId: meta.openSessionId, bodyBlocks: body.build())
  }

  static func mapToolLog(
    id: String,
    tool: HarnessToolEntry,
    context: Context
  ) -> HarnessStreamLogItem {
    let projection = buildToolContent(
      tool.content, output: tool.output, isApplied: tool.status == .completed, context: context)
    let dot: HarnessStreamLogItem.DotKind
    let note: HarnessDisplayText?
    switch tool.status {
    case .completed:
      dot = .chevron
      note = nil
    case .failed:
      dot = .failure
      note = .key(.harnessLogNoteFailed)
    case .unknown, .pending, .inProgress:
      dot = .warning
      note = .key(.harnessLogNoteUnknownStatus)
    }
    let verb = HarnessToolEntry.displayVerb(kind: tool.kind, hasDiff: projection.hasDiff)
    let safeTitle = HarnessTextSanitizer.sanitizeTitle(
      tool.title, limit: HarnessTextSanitizer.maxToolTitleLimit)
    let main = HarnessToolEntry.formatDisplaySummary(
      title: safeTitle, diffPaths: projection.diffPaths)
    return makeLog(
      id: id, dot: dot, verb: .raw(verb), main: .raw(main),
      diffStats: projection.stats, note: note,
      fileReference: projection.hasDiff
        ? nil : HarnessToolTitlePath.reference(kind: tool.kind, title: tool.title),
      bodyBlocks: projection.blocks)
  }

  static func mapOrphanToolContent(
    logId: String,
    toolId: String,
    title: String,
    content: [HarnessACPToolContent],
    context: Context
  ) -> HarnessStreamLogItem {
    let projection = buildToolContent(
      content, output: "", isApplied: false, context: context)
    let verb = projection.hasDiff ? "Edit" : "Tool"
    let rawMain = title.isEmpty ? toolId : title
    let main = HarnessTextSanitizer.sanitizeTitle(
      rawMain, limit: HarnessTextSanitizer.maxToolTitleLimit)
    return makeLog(
      id: logId, dot: .chevron, verb: .raw(verb), main: .raw(main),
      diffStats: projection.stats, bodyBlocks: projection.blocks)
  }

  static func mapSkillAccepted(id: String, skill: String, args: String?) -> HarnessStreamLogItem {
    let trimmedArgs = args?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let note: HarnessDisplayText? =
      trimmedArgs.isEmpty ? nil : .raw(HarnessTextSanitizer.sanitizeTitle(trimmedArgs, limit: 80))
    var body = BodyBuilder()
    body.appendCode(trimmedArgs)
    return makeLog(
      id: id, dot: .chevron, verb: .raw("Skill"),
      main: .raw(HarnessTextSanitizer.sanitizeTitle(skill)),
      note: note, bodyBlocks: body.build())
  }

  static func mapAgentStarted(
    info: HarnessAgentStartedEntry,
    cursor: EntryCursor,
    context: Context
  ) -> HarnessStreamLogItem {
    let summary = context.sessionsById[info.child]
    let safeModel = HarnessTextSanitizer.sanitizeOptionalTitle(
      info.model ?? currentModel(of: summary, ifKind: info.childKind))
    let modelPair = delegatedModelPair(of: summary, kind: info.childKind, model: safeModel)
    let main = HarnessTextSanitizer.sanitizeOptionalTitle(info.agent) ?? info.child
    var noteParts: [HarnessDisplayText] = []
    if let group = info.group {
      noteParts.append(
        groupNote(group: group, childId: info.child, cursor: cursor, context: context))
    }

    var body = BodyBuilder()
    if let agentSource = info.agentSource {
      body.appendDetailLine(agentLayerDetail(agentSource))
    }
    body.appendDetailLine(
      assignmentDetail(
        assigned: info.assigned, explicitlySpecified: info.explicitlySpecified,
        autoFallbackDisabled: info.autoFallbackDisabled))
    if let skill = HarnessTextSanitizer.sanitizeOptionalTitle(info.skill) {
      body.appendDetailLine(.formatString(.harnessLogDetailSkill, skill))
    }
    if let group = HarnessTextSanitizer.sanitizeOptionalTitle(info.group) {
      body.appendDetailLine(.formatString(.harnessLogDetailGroup, group))
    }
    body.appendDetailLine(.formatString(.harnessLogDetailModel, modelPair.plainText))
    let openId = summary != nil ? info.child : nil
    if let openId {
      body.appendSessionLink(
        sessionId: openId, label: .formatString(.harnessLogDetailOpenChild, openId))
    }
    return makeLog(
      id: cursor.id, dot: .done, verb: .key(.harnessLogVerbDelegate), main: .raw(main),
      modelPair: modelPair,
      note: noteParts.isEmpty ? nil : .joined(separator: " · ", noteParts),
      openSessionId: openId, bodyBlocks: body.build())
  }

  static func mapAgentResumed(
    child: String,
    childKind: HarnessAgentKind,
    group: String?,
    cursor: EntryCursor,
    context: Context
  ) -> HarnessStreamLogItem {
    let summary = context.sessionsById[child]
    var noteParts: [HarnessDisplayText] = []
    if let group {
      noteParts.append(groupNote(group: group, childId: child, cursor: cursor, context: context))
    }
    noteParts.append(.key(.harnessLogNoteResumed))
    let model = currentModel(of: summary, ifKind: childKind)
    let modelPair = delegatedModelPair(of: summary, kind: childKind, model: model)
    var body = BodyBuilder()
    if let agentSource = summary?.agentSource {
      body.appendDetailLine(agentLayerDetail(agentSource))
    }
    body.appendDetailLine(.formatString(.harnessLogDetailModel, modelPair.plainText))
    if let safeGroup = HarnessTextSanitizer.sanitizeOptionalTitle(group) {
      body.appendDetailLine(.formatString(.harnessLogDetailGroup, safeGroup))
    }
    let openId = summary != nil ? child : nil
    if let openId {
      body.appendSessionLink(
        sessionId: openId, label: .formatString(.harnessLogDetailOpenChild, openId))
    }
    return makeLog(
      id: cursor.id, dot: .done, verb: .key(.harnessLogVerbDelegate),
      main: .raw(summary?.agent ?? child),
      modelPair: modelPair,
      note: .joined(separator: " · ", noteParts), openSessionId: openId, bodyBlocks: body.build())
  }

  private static func currentModel(
    of summary: HarnessStreamSessionSummary?, ifKind kind: HarnessAgentKind
  ) -> String? {
    guard let summary, summary.kind == kind else { return nil }
    return summary.model
  }

  private static func delegatedModelPair(
    of summary: HarnessStreamSessionSummary?, kind: HarnessAgentKind, model: String?
  ) -> HarnessModelPairParts {
    let isCurrentPair = summary?.kind == kind && summary?.model == model
    return .modelPair(kind: kind, model: model, effort: isCurrentPair ? summary?.effort : nil)
  }

  private struct ToolContentProjection {
    let blocks: [HarnessStreamLogItem.BodyBlock]
    let stats: HarnessDiffStats?
    let diffPaths: [String]
    let hasDiff: Bool
  }

  private static func buildToolContent(
    _ content: [HarnessACPToolContent],
    output: String,
    isApplied: Bool,
    context: Context
  ) -> ToolContentProjection {
    var body = BodyBuilder()
    var diffPaths: [String] = []
    var totalAdded = 0
    var totalRemoved = 0
    var hasDiff = false

    for piece in content {
      if !body.canAcceptBlock, diffPaths.count >= 2 {
        if case .text(let text) = piece, text.isEmpty { continue }
        body.markTruncated()
        break
      }
      switch piece {
      case .diff(let path, let oldText, let newText):
        hasDiff = true
        let safePath = HarnessTextSanitizer.sanitizeTitle(
          path, limit: HarnessTextSanitizer.maxToolTitleLimit)
        if diffPaths.count < 2 { diffPaths.append(safePath) }
        if let result = body.appendDiff(
          path: safePath, oldText: oldText, newText: newText,
          source: isApplied ? HarnessDiffSource(path: path, newText: newText) : nil,
          diffResult: context.diffResult)
        {
          totalAdded += result.addedCount
          totalRemoved += result.removedCount
        }
      case .text(let text):
        body.appendCode(text)
      }
    }
    body.appendToolOutput(output)
    let stats: HarnessDiffStats? =
      hasDiff && (totalAdded > 0 || totalRemoved > 0)
      ? HarnessDiffStats(added: totalAdded, removed: totalRemoved) : nil
    return ToolContentProjection(
      blocks: body.build(), stats: stats, diffPaths: diffPaths, hasDiff: hasDiff)
  }

  private static func parseSkillTurn(
    summary: String,
    shown: String
  ) -> (skill: String?, text: String) {
    let tag: String? =
      summary.hasPrefix("/") ? summary : (summary.isEmpty ? nil : "/\(summary)")
    guard let tag else { return (nil, shown) }
    let trimmed = shown.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed == tag { return (tag, "") }
    if trimmed.hasPrefix(tag) {
      let rest = trimmed.dropFirst(tag.count)
      if let first = rest.first, first.isWhitespace {
        return (tag, rest.trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }
    return (tag, shown)
  }

  private static func groupNote(
    group: String,
    childId: String,
    cursor: EntryCursor,
    context: Context
  ) -> HarnessDisplayText {
    let safeGroup = HarnessTextSanitizer.sanitizeTitle(group)
    if cursor.scan.hasLaterGroupDelivery(group: group, forChild: childId, after: cursor.index) {
      return .formatString(.harnessLogNoteGroupDelivered, safeGroup)
    }
    if !cursor.scan.hasGroupDiscard(after: cursor.index),
      cursor.scan.latestGroupMembershipByChild[childId] == cursor.index,
      let snapshot = context.activeGroups.first(where: {
        $0.name == group && $0.members.contains(childId)
      })
    {
      if snapshot.pendingMembers.contains(childId) {
        return .formatGroupProgress(
          .harnessLogNoteGroupProgress, safeGroup, snapshot.reportedMemberCount,
          snapshot.members.count)
      }
      return .formatString(.harnessLogNoteGroupHeld, safeGroup)
    }
    return .formatString(.harnessLogNoteGroupOnly, safeGroup)
  }

  private static func matchedSessionId(
    from summary: String,
    in sessionsById: [String: HarnessStreamSessionSummary]
  ) -> String? {
    guard let candidate = HarnessMessages.extractLeadingSessionId(from: summary),
      sessionsById[candidate] != nil
    else { return nil }
    return candidate
  }
}
