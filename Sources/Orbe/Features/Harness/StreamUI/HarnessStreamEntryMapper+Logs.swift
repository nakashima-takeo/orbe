import Foundation

/// `HarnessStreamEntryMapper` の配信・ツール・スキル・委譲ログ写像。
extension HarnessStreamEntryMapper {
  static func mapDeliveredItem(
    id: String,
    item: HarnessDeliveredItem,
    scan: ScanInfo,
    context: Context
  ) -> MappedPiece {
    switch item.kind {
    case .human:
      return MappedPiece(
        id: id, isTurnAnchor: context.isRootSession,
        kind: .userTurn(skill: nil, text: item.shown))
    case .skill:
      let parsed = parseSkillTurn(summary: item.summary, shown: item.shown)
      return MappedPiece(
        id: id, isTurnAnchor: context.isRootSession,
        kind: .userTurn(skill: parsed.skill, text: parsed.text))
    case .fromParent:
      return MappedPiece(
        id: id, isTurnAnchor: !context.isRootSession,
        kind: .userTurn(skill: nil, text: item.shown))
    case .childDone:
      let childId = matchedSessionId(from: item.summary, in: context.sessionsById)
      let note: HarnessDisplayText? = childId.flatMap { cid in
        context.sessionsById[cid].flatMap { $0.isSuspended ? .key(.harnessLogNoteSuspended) : nil }
      }
      return makeDeliveredLogPiece(
        id: id, item: item,
        meta: DeliveredLogMeta(
          dot: .done, verb: .key(.harnessLogVerbReport), note: note, openSessionId: childId))
    case .childFailed:
      let childId = matchedSessionId(from: item.summary, in: context.sessionsById)
      return makeDeliveredLogPiece(
        id: id, item: item,
        meta: DeliveredLogMeta(
          dot: .failure, verb: .key(.harnessLogVerbFailed), openSessionId: childId))
    case .childQuestion:
      let childId = matchedSessionId(from: item.summary, in: context.sessionsById)
      let isWaiting =
        childId.flatMap { cid in
          scan.latestChildQuestionIdByChild[cid] == id
            && context.sessionsById[cid]?.state == .waitingParent
        } ?? false
      return makeDeliveredLogPiece(
        id: id, item: item,
        meta: DeliveredLogMeta(
          dot: isWaiting ? .waiting : .done, verb: .raw("AskParent"), openSessionId: childId))
    case .userAnswer:
      return makeDeliveredLogPiece(
        id: id, item: item, meta: DeliveredLogMeta(dot: .done, verb: .key(.harnessLogVerbAnswer)))
    case .notice:
      return makeDeliveredLogPiece(
        id: id, item: item,
        meta: DeliveredLogMeta(dot: .warning, verb: .key(.harnessLogVerbNotice)))
    }
  }

  private struct DeliveredLogMeta {
    let dot: HarnessStreamLogItem.DotKind
    let verb: HarnessDisplayText
    var note: HarnessDisplayText?
    var openSessionId: String?
  }

  private static func makeDeliveredLogPiece(
    id: String,
    item: HarnessDeliveredItem,
    meta: DeliveredLogMeta
  ) -> MappedPiece {
    let safeSummary = HarnessTextSanitizer.sanitizeTitle(item.summary)
    var body = BodyBuilder()
    body.appendDeliveryBody(kind: item.kind, text: item.shown)
    return .log(
      makeLog(
        id: id, dot: meta.dot, verb: meta.verb, main: .raw(safeSummary),
        note: meta.note, openSessionId: meta.openSessionId, bodyBlocks: body.build()))
  }

  static func mapToolLog(
    id: String,
    tool: HarnessToolEntry,
    isPending: Bool,
    context: Context
  ) -> HarnessStreamLogItem {
    let allowsEditorInspect = !isPending && tool.status == .completed
    let projection = buildToolContent(
      tool.content, output: tool.output, allowsEditorInspect: allowsEditorInspect, context: context)
    let dot: HarnessStreamLogItem.DotKind
    let note: HarnessDisplayText?
    if isPending {
      dot = .working
      note = .key(.harnessLogNoteRunning)
    } else {
      switch tool.status {
      case .completed:
        dot = .chevron
        note = nil
      case .failed:
        dot = .failure
        note = .key(.harnessLogNoteFailed)
      case .unknown:
        dot = .warning
        note = .key(.harnessLogNoteUnknownStatus)
      case .pending, .inProgress:
        dot = .working
        note = .key(.harnessLogNoteRunning)
      }
    }
    let verb = formattedToolVerb(kind: tool.kind, hasDiff: projection.hasDiff)
    let safeTitle = HarnessTextSanitizer.sanitizeTitle(
      tool.title, limit: HarnessTextSanitizer.maxToolTitleLimit)
    let main = formattedToolMain(title: safeTitle, diffPaths: projection.diffPaths)
    return makeLog(
      id: id, dot: dot, verb: .raw(verb), main: .raw(main),
      diffStats: projection.stats, note: note, bodyBlocks: projection.blocks)
  }

  static func mapOrphanToolContent(
    logId: String,
    toolId: String,
    title: String,
    content: [HarnessACPToolContent],
    context: Context
  ) -> HarnessStreamLogItem {
    let projection = buildToolContent(
      content, output: "", allowsEditorInspect: false, context: context)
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
    let safeRole = HarnessTextSanitizer.sanitizeTitle(info.role)
    let safeModel = HarnessTextSanitizer.sanitizeOptionalTitle(info.model ?? summary?.model)
    let modelSuffix = safeModel.map { " / \($0)" } ?? ""
    let main = "\(info.child)  \(safeRole) · \(info.childKind.rawValue)\(modelSuffix)"
    var noteParts: [HarnessDisplayText] = []
    if let group = info.group {
      noteParts.append(
        groupNote(group: group, childId: info.child, cursor: cursor, context: context))
    }
    if let stateNote = childSuspendedNote(summary) { noteParts.append(stateNote) }

    var body = BodyBuilder()
    body.appendDetailLine(roleLayerDetail(info.roleSource))
    body.appendDetailLine(assignmentDetail(assigned: info.assigned))
    if let skill = HarnessTextSanitizer.sanitizeOptionalTitle(info.skill) {
      body.appendDetailLine(.formatString(.harnessLogDetailSkill, skill))
    }
    if let group = HarnessTextSanitizer.sanitizeOptionalTitle(info.group) {
      body.appendDetailLine(.formatString(.harnessLogDetailGroup, group))
    }
    if let safeModel {
      body.appendDetailLine(.formatString(.harnessLogDetailModel, safeModel))
    }
    let openId = summary != nil ? info.child : nil
    if let openId {
      body.appendSessionLink(
        sessionId: openId, label: .formatString(.harnessLogDetailOpenChild, openId))
    }
    return makeLog(
      id: cursor.id, dot: sessionDot(summary?.state), verb: .raw("Agent"), main: .raw(main),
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
    var body = BodyBuilder()
    if let roleSource = summary?.roleSource {
      body.appendDetailLine(roleLayerDetail(roleSource))
    }
    if let model = HarnessTextSanitizer.sanitizeOptionalTitle(summary?.model) {
      body.appendDetailLine(.formatString(.harnessLogDetailModel, model))
    }
    if let safeGroup = HarnessTextSanitizer.sanitizeOptionalTitle(group) {
      body.appendDetailLine(.formatString(.harnessLogDetailGroup, safeGroup))
    }
    let openId = summary != nil ? child : nil
    if let openId {
      body.appendSessionLink(
        sessionId: openId, label: .formatString(.harnessLogDetailOpenChild, openId))
    }
    return makeLog(
      id: cursor.id, dot: sessionDot(summary?.state), verb: .raw("Agent"),
      main: .raw("\(child) · \(childKind.rawValue)"),
      note: .joined(separator: " · ", noteParts), openSessionId: openId, bodyBlocks: body.build())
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
    allowsEditorInspect: Bool,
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
          allowsEditorInspect: allowsEditorInspect, diffResult: context.diffResult)
        {
          totalAdded += result.addedCount
          totalRemoved += result.removedCount
        }
      case .text(let text):
        body.appendCode(text)
      }
    }
    body.appendCode(output)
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

  private static func formattedToolVerb(kind: String?, hasDiff: Bool) -> String {
    switch kind?.lowercased() {
    case "edit": "Edit"
    case "read": "Read"
    case "execute": "Bash"
    case "search": "Search"
    case "fetch": "Fetch"
    default: hasDiff ? "Edit" : "Tool"
    }
  }

  private static func formattedToolMain(title: String, diffPaths: [String]) -> String {
    if diffPaths.count == 1 {
      let path = diffPaths[0]
      if title.isEmpty || path == title || path.hasSuffix("/\(title)") { return path }
      if !title.contains(path) {
        return HarnessTextSanitizer.sanitizeTitle(
          "\(title)  \(path)", limit: HarnessTextSanitizer.maxToolTitleLimit)
      }
    }
    return title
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

  private static func sessionDot(_ state: HarnessSessionState?) -> HarnessStreamLogItem.DotKind {
    switch state {
    case .connecting, .working, .waitingChild, .waitingParent: .working
    case .permission, .waitingUser: .waiting
    case .done: .done
    case .failed: .failure
    case .cancelled, .idle, nil: .idle
    }
  }

  private static func childSuspendedNote(
    _ summary: HarnessStreamSessionSummary?
  ) -> HarnessDisplayText? {
    guard let summary, summary.isSuspended else { return nil }
    if summary.state == .done { return .key(.harnessLogNoteDoneSuspended) }
    return .key(.harnessLogNoteSuspended)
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
