import Foundation

/// `HarnessStreamEntryMapper` の質問・組・モデル・膠着・中断・接続・休止・未配信ログ写像。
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
      let hasContent = !q.header.isEmpty || !q.question.isEmpty || !q.options.isEmpty
      guard hasContent else { continue }
      guard body.canAcceptText else {
        body.markTruncated()
        break
      }
      body.appendProse { writer in
        var hasLine = false
        func writeLine(_ segments: String...) {
          guard !writer.truncated else { return }
          if hasLine { writer.feed("\n") }
          hasLine = true
          for segment in segments where !segment.isEmpty {
            writer.feed(segment)
            if writer.truncated { return }
          }
        }
        if !q.header.isEmpty { writeLine(q.header) }
        if !q.question.isEmpty { writeLine(q.question) }
        for option in q.options {
          if writer.truncated { break }
          if option.description.isEmpty {
            writeLine("• ", option.label)
          } else {
            writeLine("• ", option.label, " — ", option.description)
          }
        }
      }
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
    case .fallbackExhausted: noteKey = .harnessLogRejectFallbackExhausted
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
      note =
        entry.trigger.map {
          .joined(separator: " · ", [.key(.harnessLogNoteModelSwitched), .key($0.labelKey)])
        } ?? .key(.harnessLogNoteModelSwitched)
    case .fallback:
      dot = .warning
      main = [safeRequested, safeCurrent].compactMap { $0 }.joined(separator: " → ")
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
      body.appendJoinedTitles(
        entry.options.lazy.map(\.value), key: .harnessLogDetailModelOptions)
    }
    return makeLog(
      id: id, dot: dot, verb: .raw("Model"), main: .raw(main), note: note, bodyBlocks: body.build())
  }

  static func mapApprovalPolicy(
    id: String,
    entry: HarnessApprovalPolicyEntry
  ) -> HarnessStreamLogItem {
    let safeRequested = HarnessTextSanitizer.sanitizeOptionalTitle(entry.requestedMode)
    let safeApplied = HarnessTextSanitizer.sanitizeOptionalTitle(entry.appliedMode)
    let dot: HarnessStreamLogItem.DotKind
    let main: HarnessDisplayText
    let note: HarnessDisplayText
    switch entry.result {
    case .switched:
      dot = entry.appliesOnNextTurn ? .warning : .done
      if let safeApplied, let safeRequested, safeApplied != safeRequested {
        main = .joined(separator: " · ", [.key(entry.policy.labelKey), .raw(safeApplied)])
      } else {
        main = .key(entry.policy.labelKey)
      }
      note = .key(
        entry.appliesOnNextTurn
          ? .harnessLogNoteApprovalSwitchedNextTurn
          : .harnessLogNoteModelSwitched
      )
    case .fallback:
      dot = .warning
      let arrow = [safeRequested, safeApplied].compactMap { $0 }.joined(separator: " → ")
      main =
        arrow.isEmpty
        ? .key(entry.policy.labelKey)
        : .joined(separator: " · ", [.key(entry.policy.labelKey), .raw(arrow)])
      note = .key(.harnessLogNoteModelFallback)
    case .rejected:
      dot = .failure
      main = .key(entry.policy.labelKey)
      note = .key(.harnessLogNoteModelRejected)
    }
    var body = BodyBuilder()
    if let err = entry.error { body.appendCode(err) }
    body.appendDetailLine(.formatKey(.harnessLogDetailApprovalPolicy, entry.policy.labelKey))
    if let safeRequested {
      body.appendDetailLine(.formatString(.harnessLogDetailRequestedMode, safeRequested))
    }
    if let safeApplied {
      body.appendDetailLine(.formatString(.harnessLogDetailAppliedMode, safeApplied))
    }
    if entry.appliesOnNextTurn {
      body.appendDetailLine(.key(.harnessLogDetailApprovalNextTurn))
    }
    return makeLog(
      id: id, dot: dot, verb: .key(.harnessLogVerbApprovalPolicy), main: main, note: note,
      bodyBlocks: body.build())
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
      body.appendJoinedTitles(info.tools, key: .harnessLogDetailTools)
    }
    if let skills = info.allowedSkills, !skills.isEmpty {
      body.appendJoinedTitles(skills, key: .harnessLogDetailAllowedSkills)
    }
    if let roles = info.allowedRoles, !roles.isEmpty {
      body.appendJoinedTitles(roles, key: .harnessLogDetailAllowedRoles)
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

  static func assignmentDetail(assigned: Bool, autoFallbackDisabled: Bool) -> HarnessDisplayText {
    let value: L10nKey =
      if autoFallbackDisabled {
        .harnessLogDetailAssignmentExplicit
      } else if assigned {
        .harnessLogDetailAssignmentAssigned
      } else {
        .harnessLogDetailAssignmentInherited
      }
    return .formatKey(.harnessLogDetailAssignment, value)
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
    modelPair: HarnessModelPairParts? = nil,
    diffStats: HarnessDiffStats? = nil,
    note: HarnessDisplayText? = nil,
    openSessionId: String? = nil,
    isWarningEmphasis: Bool = false,
    bodyBlocks: [HarnessStreamLogItem.BodyBlock] = []
  ) -> HarnessStreamLogItem {
    HarnessStreamLogItem(
      id: id, dot: dot, verb: verb, main: main, modelPair: modelPair, diffStats: diffStats,
      note: note, openSessionId: openSessionId, isWarningEmphasis: isWarningEmphasis,
      bodyBlocks: bodyBlocks)
  }
}
