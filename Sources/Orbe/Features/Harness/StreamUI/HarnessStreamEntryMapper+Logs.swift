import Foundation

/// `HarnessStreamEntryMapper` の配信ログ・ツール・スキル・委譲ログ写像。
extension HarnessStreamEntryMapper {
  static func mapDeliveredLog(
    id: String,
    item: HarnessDeliveredItem,
    context: Context
  ) -> HarnessStreamLogItem {
    let matchedChildId = matchedSessionId(from: item.summary, in: context.sessionsById)
    let body: [HarnessStreamLogItem.BodyBlock] =
      item.shown.isEmpty ? [] : [bodyBlock(for: item.kind, text: item.shown)]

    switch item.kind {
    case .childDone:
      let note: HarnessDisplayText? = matchedChildId.flatMap { cid in
        context.sessionsById[cid].flatMap { $0.isConnected ? nil : .key(.harnessLogNoteSuspended) }
      }
      return makeLog(
        id: id, dot: .done, verb: .key(.harnessLogVerbReport), main: .raw(item.summary),
        note: note, openSessionId: matchedChildId, bodyBlocks: body)
    case .childFailed:
      return makeLog(
        id: id, dot: .failure, verb: .key(.harnessLogVerbFailed), main: .raw(item.summary),
        openSessionId: matchedChildId, bodyBlocks: body)
    case .childQuestion:
      let isWaiting =
        matchedChildId.flatMap { context.sessionsById[$0]?.state == .waitingParent } ?? false
      return makeLog(
        id: id, dot: isWaiting ? .waiting : .done, verb: .raw("AskParent"),
        main: .raw(item.summary), openSessionId: matchedChildId, bodyBlocks: body)
    case .userAnswer:
      return makeLog(
        id: id, dot: .done, verb: .key(.harnessLogVerbAnswer), main: .raw(item.summary),
        bodyBlocks: body)
    case .notice:
      return makeLog(
        id: id, dot: .warning, verb: .key(.harnessLogVerbNotice), main: .raw(item.summary),
        bodyBlocks: body)
    case .human, .skill, .fromParent:
      return makeLog(
        id: id, dot: .chevron, verb: .raw("Message"), main: .raw(item.summary), bodyBlocks: body)
    }
  }

  static func mapToolLog(
    id: String,
    tool: HarnessToolEntry,
    isPending: Bool,
    context: Context
  ) -> HarnessStreamLogItem {
    let projection = buildToolContent(tool.content, output: tool.output, context: context)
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
    let main = formattedToolMain(title: tool.title, diffPaths: projection.diffPaths)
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
    let projection = buildToolContent(content, output: "", context: context)
    let verb = projection.hasDiff ? "Edit" : "Tool"
    let main = title.isEmpty ? toolId : title
    return makeLog(
      id: logId, dot: .chevron, verb: .raw(verb), main: .raw(main),
      diffStats: projection.stats, bodyBlocks: projection.blocks)
  }

  static func mapSkillAccepted(id: String, skill: String, args: String?) -> HarnessStreamLogItem {
    let trimmedArgs = args?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let note: HarnessDisplayText? =
      trimmedArgs.isEmpty ? nil : .raw(HarnessTextSanitizer.sanitizeTitle(trimmedArgs, limit: 80))
    let body: [HarnessStreamLogItem.BodyBlock] = trimmedArgs.isEmpty ? [] : [.code(trimmedArgs)]
    return makeLog(
      id: id, dot: .chevron, verb: .raw("Skill"), main: .raw(skill), note: note, bodyBlocks: body)
  }

  static func mapAgentStarted(
    info: HarnessAgentStartedEntry,
    cursor: EntryCursor,
    context: Context
  ) -> HarnessStreamLogItem {
    let summary = context.sessionsById[info.child]
    let resolvedModel = info.model ?? summary?.model
    let modelSuffix = resolvedModel.map { " / \($0)" } ?? ""
    let main = "\(info.child)  \(info.role) · \(info.childKind.rawValue)\(modelSuffix)"
    var noteParts: [HarnessDisplayText] = []
    if let group = info.group {
      noteParts.append(
        groupNote(group: group, childId: info.child, cursor: cursor, context: context))
    }
    if let stateNote = childSuspendedNote(summary) { noteParts.append(stateNote) }

    var body: [HarnessStreamLogItem.BodyBlock] = [
      .detailLine(roleLayerDetail(info.roleSource)),
      .detailLine(assignmentDetail(assigned: info.assigned)),
    ]
    if let skill = info.skill, !skill.isEmpty {
      body.append(.detailLine(.formatString(.harnessLogDetailSkill, skill)))
    }
    if let group = info.group {
      body.append(.detailLine(.formatString(.harnessLogDetailGroup, group)))
    }
    if let resolvedModel {
      body.append(.detailLine(.formatString(.harnessLogDetailModel, resolvedModel)))
    }
    let openId = summary != nil ? info.child : nil
    if let openId {
      body.append(
        .sessionLink(sessionId: openId, label: .formatString(.harnessLogDetailOpenChild, openId)))
    }
    return makeLog(
      id: cursor.id, dot: sessionDot(summary?.state), verb: .raw("Agent"), main: .raw(main),
      note: noteParts.isEmpty ? nil : .joined(separator: " · ", noteParts),
      openSessionId: openId, bodyBlocks: body)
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
    var body: [HarnessStreamLogItem.BodyBlock] = []
    if let roleSource = summary?.roleSource {
      body.append(.detailLine(roleLayerDetail(roleSource)))
    }
    if let model = summary?.model {
      body.append(.detailLine(.formatString(.harnessLogDetailModel, model)))
    }
    if let group {
      body.append(.detailLine(.formatString(.harnessLogDetailGroup, group)))
    }
    let openId = summary != nil ? child : nil
    if let openId {
      body.append(
        .sessionLink(sessionId: openId, label: .formatString(.harnessLogDetailOpenChild, openId)))
    }
    return makeLog(
      id: cursor.id, dot: sessionDot(summary?.state), verb: .raw("Agent"),
      main: .raw("\(child) · \(childKind.rawValue)"),
      note: .joined(separator: " · ", noteParts), openSessionId: openId, bodyBlocks: body)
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
    context: Context
  ) -> ToolContentProjection {
    var blocks: [HarnessStreamLogItem.BodyBlock] = []
    var diffPaths: [String] = []
    var totalAdded = 0
    var totalRemoved = 0
    var hasDiff = false

    for piece in content {
      switch piece {
      case .diff(let path, let oldText, let newText):
        hasDiff = true
        diffPaths.append(path)
        let result = context.diffResult(oldText, newText)
        totalAdded += result.addedCount
        totalRemoved += result.removedCount
        blocks.append(.diff(path: path, result: result))
      case .text(let text):
        if !text.isEmpty { blocks.append(.code(text)) }
      }
    }
    if !output.isEmpty { blocks.append(.code(output)) }
    let stats: HarnessDiffStats? =
      hasDiff && (totalAdded > 0 || totalRemoved > 0)
      ? HarnessDiffStats(added: totalAdded, removed: totalRemoved) : nil
    return ToolContentProjection(
      blocks: blocks, stats: stats, diffPaths: diffPaths, hasDiff: hasDiff)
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
      if !title.contains(path) { return "\(title)  \(path)" }
    }
    return title
  }

  private static func groupNote(
    group: String,
    childId: String,
    cursor: EntryCursor,
    context: Context
  ) -> HarnessDisplayText {
    if cursor.scan.hasLaterGroupDelivery(group: group, after: cursor.index) {
      return .formatString(.harnessLogNoteGroupDelivered, group)
    }
    if cursor.scan.latestGroupMembershipByChild[childId] == cursor.index,
      let snapshot = context.activeGroups.first(where: {
        $0.name == group && $0.members.contains(childId)
      })
    {
      if snapshot.pendingMembers.contains(childId) {
        return .formatGroupProgress(
          .harnessLogNoteGroupProgress, group, snapshot.reportedMemberCount, snapshot.members.count)
      }
      return .formatString(.harnessLogNoteGroupHeld, group)
    }
    return .formatString(.harnessLogNoteGroupOnly, group)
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
    guard let summary, !summary.isConnected else { return nil }
    if summary.state == .done { return .key(.harnessLogNoteDoneSuspended) }
    if summary.state != .working && summary.state != .connecting {
      return .key(.harnessLogNoteSuspended)
    }
    return nil
  }

  private static func matchedSessionId(
    from summary: String,
    in sessionsById: [String: HarnessStreamSessionSummary]
  ) -> String? {
    guard let candidate = extractLeadingSessionId(from: summary),
      sessionsById[candidate] != nil
    else { return nil }
    return candidate
  }
}
