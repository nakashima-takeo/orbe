import Foundation

/// `HarnessStreamEntryMapper` の質問・組・モデル・膠着・結果・中断・接続・休止・未配信ログ写像。
extension HarnessStreamEntryMapper {
  static func mapAskParentAccepted(
    id: String,
    question: String,
    isWaiting: Bool
  ) -> HarnessStreamLogItem {
    let summary = HarnessTextSanitizer.sanitizeTitle(question, limit: 100)
    var body = BodyBuilder()
    body.appendProse(question)
    return makeLog(
      id: id, dot: isWaiting ? .waiting : .done, verb: .raw("AskParent"),
      main: .raw(summary), note: .key(.harnessLogNoteAskParent), bodyBlocks: body.build())
  }

  static func mapAskUserAccepted(
    id: String,
    questionId: String,
    questions: [HarnessUserQuestion],
    isWaiting: Bool
  ) -> HarnessStreamLogItem {
    let first = questions.first
    let rawMain = (first?.header.isEmpty == false ? first?.header : first?.question) ?? questionId
    let main = HarnessTextSanitizer.sanitizeTitle(rawMain, limit: 100)
    let note: HarnessDisplayText? =
      questions.count > 1 ? .formatCount(.harnessLogNoteQuestionCount, questions.count) : nil
    var body = BodyBuilder()
    for q in questions {
      var lines: [String] = []
      if !q.header.isEmpty { lines.append(q.header) }
      if !q.question.isEmpty { lines.append(q.question) }
      for option in q.options {
        let desc = option.description.isEmpty ? "" : " — \(option.description)"
        lines.append("• \(option.label)\(desc)")
      }
      body.appendProse(lines.joined(separator: "\n"))
    }
    return makeLog(
      id: id, dot: isWaiting ? .waiting : .done, verb: .raw("AskUser"),
      main: .raw(main), note: note, bodyBlocks: body.build())
  }

  static func mapUserAnswered(
    id: String,
    questionId: String,
    answers: [String]
  ) -> HarnessStreamLogItem {
    let summary = HarnessTextSanitizer.sanitizeTitle(answers.joined(separator: " / "), limit: 100)
    let bodyText = answers.map { "• \($0)" }.joined(separator: "\n")
    var body = BodyBuilder()
    body.appendProse(bodyText)
    return makeLog(
      id: id, dot: .done, verb: .key(.harnessLogVerbAnswer), main: .raw(summary),
      note: .raw(HarnessTextSanitizer.sanitizeTitle(questionId)), bodyBlocks: body.build())
  }

  static func mapToolRejected(
    id: String,
    tool: String,
    error: String,
    reason: HarnessToolRejectReason?
  ) -> HarnessStreamLogItem {
    let noteKey: L10nKey
    switch reason {
    case .interrupted: noteKey = .harnessLogRejectInterrupted
    case .skillUnavailable, .roleSkillUnavailable: noteKey = .harnessLogRejectSkillUnavailable
    case .roleUnavailable: noteKey = .harnessLogRejectRoleUnavailable
    case nil: noteKey = .harnessLogRejectGeneric
    }
    var body = BodyBuilder()
    body.appendCode(error)
    return makeLog(
      id: id, dot: .failure, verb: .raw(HarnessTextSanitizer.sanitizeTitle(tool)),
      main: .raw(HarnessTextSanitizer.sanitizeTitle(error, limit: 100)),
      note: .key(noteKey), bodyBlocks: body.build())
  }

  static func mapAutoApproved(id: String, title: String) -> HarnessStreamLogItem {
    let safeTitle = HarnessTextSanitizer.sanitizeTitle(
      title, limit: HarnessTextSanitizer.maxToolTitleLimit)
    var body = BodyBuilder()
    body.appendCode(title)
    return makeLog(
      id: id, dot: .done, verb: .key(.harnessLogVerbAutoApproved),
      main: .raw(safeTitle), note: .key(.harnessLogNoteAuto),
      bodyBlocks: body.build())
  }

  static func mapGroupHeld(
    id: String,
    group: String,
    waitingFor: HarnessGroupWaitingFor,
    dot: HarnessStreamLogItem.DotKind
  ) -> HarnessStreamLogItem {
    let safeGroup = HarnessTextSanitizer.sanitizeTitle(group)
    let note: HarnessDisplayText
    let detail: HarnessDisplayText
    switch waitingFor {
    case .turnEnd:
      note = .key(.harnessLogNoteGroupWaitingTurnEnd)
      detail = .key(.harnessLogDetailGroupHeldTurnEnd)
    case .sessions(let ids):
      let joined = ids.map { HarnessTextSanitizer.sanitizeTitle($0) }.joined(separator: "・")
      note = .formatString(.harnessLogNoteGroupWaitingSessions, joined)
      detail = .formatString(.harnessLogDetailGroupHeldSessions, joined)
    }
    var body = BodyBuilder()
    body.appendDetailLine(.formatString(.harnessLogDetailGroup, safeGroup))
    body.appendDetailLine(detail)
    return makeLog(
      id: id, dot: dot, verb: .raw("Group"),
      main: .raw(safeGroup), note: note, bodyBlocks: body.build())
  }

  static func mapGroupDelivered(
    id: String,
    group: String,
    children: [String],
    context: Context
  ) -> HarnessStreamLogItem {
    let safeGroup = HarnessTextSanitizer.sanitizeTitle(group)
    let safeChildren = children.map { HarnessTextSanitizer.sanitizeTitle($0) }
    let joined = safeChildren.joined(separator: "・")
    let main = joined.isEmpty ? safeGroup : "\(safeGroup) — \(joined)"
    var body = BodyBuilder()
    for cid in children {
      if context.sessionsById[cid] != nil {
        body.appendSessionLink(
          sessionId: cid, label: .formatString(.harnessLogDetailOpenChild, cid))
      } else {
        body.appendDetailLine(.raw(HarnessTextSanitizer.sanitizeTitle(cid)))
      }
    }
    return makeLog(
      id: id, dot: .done, verb: .raw("Group"), main: .raw(main),
      note: .key(.harnessLogNoteGroupBatchDelivered), bodyBlocks: body.build())
  }

  static func mapModel(id: String, entry: HarnessModelEntry) -> HarnessStreamLogItem {
    let safeRequested = HarnessTextSanitizer.sanitizeOptionalTitle(entry.requested)
    let safeCurrent = HarnessTextSanitizer.sanitizeOptionalTitle(entry.current)
    let dot: HarnessStreamLogItem.DotKind
    let main: String
    let note: HarnessDisplayText
    switch entry.result {
    case .switched:
      dot = .done
      main = safeCurrent ?? safeRequested ?? ""
      note = .key(.harnessLogNoteModelSwitched)
    case .fallback:
      dot = .warning
      if let safeCurrent {
        main = "\(safeRequested ?? "") → \(safeCurrent)"
      } else {
        main = safeRequested ?? ""
      }
      note = .key(.harnessLogNoteModelFallback)
    case .rejected:
      dot = .failure
      main = safeRequested ?? ""
      note = .key(.harnessLogNoteModelRejected)
    case .listed:
      dot = .chevron
      main = safeCurrent ?? ""
      note = .plural(
        count: entry.options.count,
        one: .harnessLogNoteCountOne,
        other: .harnessLogNoteCountOther)
    }
    var body = BodyBuilder()
    if let err = entry.error { body.appendCode(err) }
    if let safeRequested {
      body.appendDetailLine(.formatString(.harnessLogDetailRequestedModel, safeRequested))
    }
    if let safeCurrent {
      body.appendDetailLine(.formatString(.harnessLogDetailCurrentModel, safeCurrent))
    }
    if !entry.options.isEmpty {
      let opts = HarnessTextSanitizer.sanitizeTitle(
        entry.options.map { HarnessTextSanitizer.sanitizeTitle($0.value) }.joined(separator: ", "),
        limit: HarnessTextSanitizer.maxToolTitleLimit)
      body.appendDetailLine(.formatString(.harnessLogDetailModelOptions, opts))
    }
    return makeLog(
      id: id, dot: dot, verb: .raw("Model"), main: .raw(main), note: note, bodyBlocks: body.build())
  }

  static func mapDeadlock(
    id: String,
    waitingChildren: [String],
    context: Context
  ) -> HarnessStreamLogItem {
    let joined = waitingChildren.map { HarnessTextSanitizer.sanitizeTitle($0) }.joined(
      separator: "・")
    var body = BodyBuilder()
    body.appendDetailLine(.key(.harnessLogDeadlockGuidance))
    for cid in waitingChildren where context.sessionsById[cid] != nil {
      body.appendSessionLink(
        sessionId: cid, label: .formatString(.harnessLogDetailOpenChild, cid))
    }
    return makeLog(
      id: id, dot: .warning, verb: .key(.harnessLogVerbWarning),
      main: .formatString(.harnessLogDeadlockMain, joined),
      note: .key(.harnessLogNoteDeadlock), isWarningEmphasis: true, bodyBlocks: body.build())
  }

  static func mapOutcome(id: String, outcome: HarnessTurnOutcome) -> HarnessStreamLogItem? {
    switch outcome {
    case .completed(_, _, let held):
      guard held else { return nil }
      return makeLog(
        id: id, dot: .idle, verb: .key(.harnessLogVerbReport),
        main: .key(.harnessLogReportDeferredMain), note: .key(.harnessLogNoteReportDeferred))
    case .cancelled(let cause):
      return makeLog(
        id: id, dot: .warning, verb: .key(.harnessLogVerbCancelled),
        main: .key(cancelCauseKey(cause)))
    case .failed(let reason, let waits):
      var body = BodyBuilder()
      body.appendCode(reason)
      for wait in waits { body.appendDetailLine(waitDetail(wait)) }
      let note: HarnessDisplayText? =
        waits.isEmpty
        ? nil
        : .plural(
          count: waits.count,
          one: .harnessLogNoteWaitsCountOne,
          other: .harnessLogNoteWaitsCountOther)
      return makeLog(
        id: id, dot: .failure, verb: .key(.harnessLogVerbFailed),
        main: .raw(HarnessTextSanitizer.sanitizeTitle(reason, limit: 100)),
        note: note, bodyBlocks: body.build())
    }
  }

  static func mapCancelled(
    id: String,
    cause: HarnessCancelCause,
    waits: [HarnessWait]
  ) -> HarnessStreamLogItem {
    let note: HarnessDisplayText? =
      waits.isEmpty
      ? nil
      : .plural(
        count: waits.count,
        one: .harnessLogNoteRemainingWaitsOne,
        other: .harnessLogNoteRemainingWaitsOther)
    var body = BodyBuilder()
    for wait in waits { body.appendDetailLine(waitDetail(wait)) }
    return makeLog(
      id: id, dot: .warning, verb: .key(.harnessLogVerbCancelled),
      main: .key(cancelCauseKey(cause)), note: note, bodyBlocks: body.build())
  }

  static func mapConnected(id: String, info: HarnessConnectedEntry) -> HarnessStreamLogItem {
    let safeAgent = HarnessTextSanitizer.sanitizeTitle(info.agent)
    let safeVersion = HarnessTextSanitizer.sanitizeOptionalTitle(info.version)
    let safeModel = HarnessTextSanitizer.sanitizeOptionalTitle(info.model)
    let versionSuffix = safeVersion.map { " \($0)" } ?? ""
    let modelSuffix = safeModel.map { " / \($0)" } ?? ""
    var body = BodyBuilder()
    if let role = HarnessTextSanitizer.sanitizeOptionalTitle(info.role) {
      body.appendDetailLine(.raw(role))
    }
    if let source = info.roleSource { body.appendDetailLine(roleLayerDetail(source)) }
    let delivery = info.systemPromptDelivery == .standard ? "standard" : "antigravityMeta"
    body.appendDetailLine(.formatString(.harnessLogDetailSystemPrompt, delivery))
    if !info.tools.isEmpty {
      let tools = HarnessTextSanitizer.sanitizeTitle(
        info.tools.map { HarnessTextSanitizer.sanitizeTitle($0) }.joined(separator: ", "),
        limit: HarnessTextSanitizer.maxToolTitleLimit)
      body.appendDetailLine(.formatString(.harnessLogDetailTools, tools))
    }
    if let skills = info.allowedSkills, !skills.isEmpty {
      let joined = HarnessTextSanitizer.sanitizeTitle(
        skills.map { HarnessTextSanitizer.sanitizeTitle($0) }.joined(separator: ", "),
        limit: HarnessTextSanitizer.maxToolTitleLimit)
      body.appendDetailLine(.formatString(.harnessLogDetailAllowedSkills, joined))
    }
    if let roles = info.allowedRoles, !roles.isEmpty {
      let joined = HarnessTextSanitizer.sanitizeTitle(
        roles.map { HarnessTextSanitizer.sanitizeTitle($0) }.joined(separator: ", "),
        limit: HarnessTextSanitizer.maxToolTitleLimit)
      body.appendDetailLine(.formatString(.harnessLogDetailAllowedRoles, joined))
    }
    return makeLog(
      id: id, dot: .chevron, verb: .key(.harnessLogVerbConnected),
      main: .raw("\(safeAgent)\(versionSuffix)\(modelSuffix)"),
      note: .key(info.resumed ? .harnessLogNoteReconnected : .harnessLogNoteConnected),
      bodyBlocks: body.build())
  }

  static func mapReleased(id: String, exited: Bool) -> HarnessStreamLogItem {
    makeLog(
      id: id, dot: .idle, verb: .key(.harnessLogVerbReleased),
      main: .key(exited ? .harnessLogReleasedExited : .harnessLogReleasedSuspended),
      note: .key(.harnessLogNoteSuspended))
  }

  static func mapUndelivered(id: String, items: [HarnessDelivery]) -> HarnessStreamLogItem {
    let summary = items.map(\.summary).joined(separator: " / ")
    let main = HarnessTextSanitizer.sanitizeTitle(summary, limit: 100)
    var body = BodyBuilder()
    for item in items {
      let safeSummary = HarnessTextSanitizer.sanitizeTitle(item.summary)
      body.appendDetailLine(.raw("[\(item.kind.rawValue)] \(safeSummary)"))
      body.appendDeliveryBody(kind: item.kind, text: item.shown)
    }
    return makeLog(
      id: id, dot: .warning, verb: .key(.harnessLogVerbUndelivered), main: .raw(main),
      note: .plural(
        count: items.count,
        one: .harnessLogNoteCountOne,
        other: .harnessLogNoteCountOther),
      bodyBlocks: body.build())
  }

  static func roleLayerDetail(_ source: HarnessRoleSource) -> HarnessDisplayText {
    .formatKey(
      .harnessLogDetailRoleLayer,
      source == .user ? .harnessRoleSourceUser : .harnessRoleSourceRepository)
  }

  static func assignmentDetail(assigned: Bool) -> HarnessDisplayText {
    .formatKey(
      .harnessLogDetailAssignment,
      assigned ? .harnessLogDetailAssignmentAssigned : .harnessLogDetailAssignmentInherited)
  }

  static func cancelCauseKey(_ cause: HarnessCancelCause) -> L10nKey {
    cause == .interrupt ? .harnessLogCancelByInterrupt : .harnessLogCancelByExit
  }

  static func waitDetail(_ wait: HarnessWait) -> HarnessDisplayText {
    switch wait {
    case .child(let id): .formatString(.harnessLogDetailWaitChild, id)
    case .parent: .key(.harnessLogDetailWaitParent)
    case .user(let id): .formatString(.harnessLogDetailWaitUser, id)
    }
  }

  static func makeLog(
    id: String,
    dot: HarnessStreamLogItem.DotKind,
    verb: HarnessDisplayText,
    main: HarnessDisplayText,
    diffStats: HarnessDiffStats? = nil,
    note: HarnessDisplayText? = nil,
    openSessionId: String? = nil,
    isWarningEmphasis: Bool = false,
    bodyBlocks: [HarnessStreamLogItem.BodyBlock] = []
  ) -> HarnessStreamLogItem {
    HarnessStreamLogItem(
      id: id, dot: dot, verb: verb, main: main, diffStats: diffStats, note: note,
      openSessionId: openSessionId, isWarningEmphasis: isWarningEmphasis, bodyBlocks: bodyBlocks)
  }
}
