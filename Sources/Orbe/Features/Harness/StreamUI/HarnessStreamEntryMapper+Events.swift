import Foundation

/// `HarnessStreamEntryMapper` の質問・組・モデル・膠着・結果・中断・接続・休止・未配信ログ写像。
extension HarnessStreamEntryMapper {
  static func mapAskParentAccepted(
    id: String,
    question: String,
    isWaiting: Bool
  ) -> HarnessStreamLogItem {
    let summary = HarnessTextSanitizer.sanitizeTitle(question, limit: 100)
    return makeLog(
      id: id, dot: isWaiting ? .waiting : .done, verb: .raw("AskParent"),
      main: .raw(summary), note: .key(.harnessLogNoteAskParent), bodyBlocks: [.prose(question)])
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
    let blocks = questions.map { q -> HarnessStreamLogItem.BodyBlock in
      var lines: [String] = []
      if !q.header.isEmpty { lines.append(q.header) }
      if !q.question.isEmpty { lines.append(q.question) }
      for option in q.options {
        let desc = option.description.isEmpty ? "" : " — \(option.description)"
        lines.append("• \(option.label)\(desc)")
      }
      return .prose(lines.joined(separator: "\n"))
    }
    return makeLog(
      id: id, dot: isWaiting ? .waiting : .done, verb: .raw("AskUser"),
      main: .raw(main), note: note, bodyBlocks: blocks)
  }

  static func mapUserAnswered(
    id: String,
    questionId: String,
    answers: [String]
  ) -> HarnessStreamLogItem {
    let summary = HarnessTextSanitizer.sanitizeTitle(answers.joined(separator: " / "), limit: 100)
    let bodyText = answers.map { "• \($0)" }.joined(separator: "\n")
    return makeLog(
      id: id, dot: .done, verb: .key(.harnessLogVerbAnswer), main: .raw(summary),
      note: .raw(questionId), bodyBlocks: bodyText.isEmpty ? [] : [.prose(bodyText)])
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
    case .skillUnavailable: noteKey = .harnessLogRejectSkillUnavailable
    case .roleUnavailable, .roleSkillUnavailable: noteKey = .harnessLogRejectRoleUnavailable
    case nil: noteKey = .harnessLogRejectGeneric
    }
    return makeLog(
      id: id, dot: .failure, verb: .raw(tool),
      main: .raw(HarnessTextSanitizer.sanitizeTitle(error, limit: 100)),
      note: .key(noteKey), bodyBlocks: error.isEmpty ? [] : [.code(error)])
  }

  static func mapAutoApproved(id: String, title: String) -> HarnessStreamLogItem {
    makeLog(
      id: id, dot: .done, verb: .key(.harnessLogVerbAutoApproved),
      main: .raw(title), note: .key(.harnessLogNoteAuto),
      bodyBlocks: title.isEmpty ? [] : [.code(title)])
  }

  static func mapGroupHeld(
    id: String,
    group: String,
    waitingFor: HarnessGroupWaitingFor,
    isDelivered: Bool
  ) -> HarnessStreamLogItem {
    let note: HarnessDisplayText
    let detail: HarnessDisplayText
    switch waitingFor {
    case .turnEnd:
      note = .key(.harnessLogNoteGroupWaitingTurnEnd)
      detail = .key(.harnessLogDetailGroupHeldTurnEnd)
    case .sessions(let ids):
      let joined = ids.joined(separator: "・")
      note = .formatString(.harnessLogNoteGroupWaitingSessions, joined)
      detail = .formatString(.harnessLogDetailGroupHeldSessions, joined)
    }
    return makeLog(
      id: id, dot: isDelivered ? .done : .working, verb: .raw("Group"),
      main: .raw(group), note: note,
      bodyBlocks: [.detailLine(.formatString(.harnessLogDetailGroup, group)), .detailLine(detail)])
  }

  static func mapGroupDelivered(
    id: String,
    group: String,
    children: [String],
    context: Context
  ) -> HarnessStreamLogItem {
    let joined = children.joined(separator: "・")
    let main = joined.isEmpty ? group : "\(group) — \(joined)"
    let blocks: [HarnessStreamLogItem.BodyBlock] = children.map { cid in
      if context.sessionsById[cid] != nil {
        return .sessionLink(sessionId: cid, label: .formatString(.harnessLogDetailOpenChild, cid))
      }
      return .detailLine(.raw(cid))
    }
    return makeLog(
      id: id, dot: .done, verb: .raw("Group"), main: .raw(main),
      note: .key(.harnessLogNoteGroupBatchDelivered), bodyBlocks: blocks)
  }

  static func mapModel(id: String, entry: HarnessModelEntry) -> HarnessStreamLogItem {
    let dot: HarnessStreamLogItem.DotKind
    let main: String
    let note: HarnessDisplayText
    switch entry.result {
    case .switched:
      dot = .done
      main = entry.current ?? entry.requested ?? ""
      note = .key(.harnessLogNoteModelSwitched)
    case .fallback:
      dot = .warning
      main = "\(entry.requested ?? "") → \(entry.current ?? "")"
      note = .key(.harnessLogNoteModelFallback)
    case .rejected:
      dot = .failure
      main = entry.requested ?? ""
      note = .key(.harnessLogNoteModelRejected)
    case .listed:
      dot = .chevron
      main = entry.current ?? ""
      note = .formatCount(.harnessLogNoteCount, entry.options.count)
    }
    var body: [HarnessStreamLogItem.BodyBlock] = []
    if let err = entry.error, !err.isEmpty { body.append(.code(err)) }
    if let req = entry.requested, !req.isEmpty {
      body.append(.detailLine(.formatString(.harnessLogDetailRequestedModel, req)))
    }
    if let cur = entry.current, !cur.isEmpty {
      body.append(.detailLine(.formatString(.harnessLogDetailCurrentModel, cur)))
    }
    if !entry.options.isEmpty {
      let opts = entry.options.map(\.value).joined(separator: ", ")
      body.append(.detailLine(.formatString(.harnessLogDetailModelOptions, opts)))
    }
    return makeLog(
      id: id, dot: dot, verb: .raw("Model"), main: .raw(main), note: note, bodyBlocks: body)
  }

  static func mapDeadlock(
    id: String,
    waitingChildren: [String],
    context: Context
  ) -> HarnessStreamLogItem {
    let joined = waitingChildren.joined(separator: "・")
    var body: [HarnessStreamLogItem.BodyBlock] = [.detailLine(.key(.harnessLogDeadlockGuidance))]
    for cid in waitingChildren where context.sessionsById[cid] != nil {
      body.append(
        .sessionLink(sessionId: cid, label: .formatString(.harnessLogDetailOpenChild, cid)))
    }
    return makeLog(
      id: id, dot: .warning, verb: .key(.harnessLogVerbWarning),
      main: .formatString(.harnessLogDeadlockMain, joined),
      note: .key(.harnessLogNoteDeadlock), isWarningEmphasis: true, bodyBlocks: body)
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
      var body: [HarnessStreamLogItem.BodyBlock] = reason.isEmpty ? [] : [.code(reason)]
      body.append(contentsOf: waits.map { .detailLine(waitDetail($0)) })
      let note: HarnessDisplayText? =
        waits.isEmpty ? nil : .formatCount(.harnessLogNoteWaitsCount, waits.count)
      return makeLog(
        id: id, dot: .failure, verb: .key(.harnessLogVerbFailed),
        main: .raw(HarnessTextSanitizer.sanitizeTitle(reason, limit: 100)),
        note: note, bodyBlocks: body)
    }
  }

  static func mapCancelled(
    id: String,
    cause: HarnessCancelCause,
    waits: [HarnessWait]
  ) -> HarnessStreamLogItem {
    let note: HarnessDisplayText? =
      waits.isEmpty ? nil : .formatCount(.harnessLogNoteRemainingWaits, waits.count)
    return makeLog(
      id: id, dot: .warning, verb: .key(.harnessLogVerbCancelled),
      main: .key(cancelCauseKey(cause)), note: note,
      bodyBlocks: waits.map { .detailLine(waitDetail($0)) })
  }

  static func mapConnected(id: String, info: HarnessConnectedEntry) -> HarnessStreamLogItem {
    let version = info.version.isEmpty ? "" : " \(info.version)"
    let model = info.model.map { " / \($0)" } ?? ""
    var body: [HarnessStreamLogItem.BodyBlock] = []
    if let role = info.role { body.append(.detailLine(.raw(role))) }
    if let source = info.roleSource { body.append(.detailLine(roleLayerDetail(source))) }
    let delivery = info.systemPromptDelivery == .standard ? "standard" : "antigravityMeta"
    body.append(.detailLine(.formatString(.harnessLogDetailSystemPrompt, delivery)))
    if !info.tools.isEmpty {
      let tools = info.tools.joined(separator: ", ")
      body.append(.detailLine(.formatString(.harnessLogDetailTools, tools)))
    }
    if let skills = info.allowedSkills, !skills.isEmpty {
      let joined = skills.joined(separator: ", ")
      body.append(.detailLine(.formatString(.harnessLogDetailAllowedSkills, joined)))
    }
    if let roles = info.allowedRoles, !roles.isEmpty {
      let joined = roles.joined(separator: ", ")
      body.append(.detailLine(.formatString(.harnessLogDetailAllowedRoles, joined)))
    }
    return makeLog(
      id: id, dot: .chevron, verb: .key(.harnessLogVerbConnected),
      main: .raw("\(info.agent)\(version)\(model)"),
      note: .key(info.resumed ? .harnessLogNoteReconnected : .harnessLogNoteConnected),
      bodyBlocks: body)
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
    var body: [HarnessStreamLogItem.BodyBlock] = []
    for item in items {
      body.append(.detailLine(.raw("[\(item.kind.rawValue)] \(item.summary)")))
      if !item.shown.isEmpty { body.append(bodyBlock(for: item.kind, text: item.shown)) }
    }
    return makeLog(
      id: id, dot: .warning, verb: .key(.harnessLogVerbUndelivered), main: .raw(main),
      note: .formatCount(.harnessLogNoteCount, items.count), bodyBlocks: body)
  }

  static func bodyBlock(
    for kind: HarnessDeliveryKind,
    text: String
  ) -> HarnessStreamLogItem.BodyBlock {
    switch kind {
    case .childFailed, .notice: .code(text)
    case .human, .skill, .fromParent, .childDone, .childQuestion, .userAnswer: .prose(text)
    }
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
