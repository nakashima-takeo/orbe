import Foundation

/// 確定履歴（24 種）および進行中エントリ（3 種）をストリーム表示アイテムへ変換し、連続する作業ステップを作業グループへ畳む純関数群。
enum HarnessStreamEntryMapper {
  static let maxBodyBlocks = 16
  static let maxBodyTextBytes = 64 * 1024
  static let maxBodyTextLines = 400
  static let maxBodyScanScalars = maxBodyTextBytes * 8

  struct Context {
    let isRootSession: Bool
    let sessionsById: [String: HarnessStreamSessionSummary]
    let activeGroups: [HarnessGroupTracker.GroupSnapshot]
    let activeInquiries: [HarnessInquiry]
    let sessionWaits: [HarnessWait]
    let markdownBlocks: (String) -> [PrCommentBlock]
    let diffResult: (String?, String) -> HarnessDiffResult
  }

  struct CommittedProjection {
    let items: [HarnessStreamItem]
    let turnAnchorIDs: [String]
    /// `applyToolContents` 適用後の正規化確定配列の件数（次に確定するエントリの位置）。
    let nextEntryIndex: Int
    /// 確定末尾でまだ閉じていない作業区間（後続の進行中作業ステップと 1 グループへ合流させる）。
    let trailingOpenWorkRun: OpenWorkRun?

    static let empty = CommittedProjection(
      items: [], turnAnchorIDs: [], nextEntryIndex: 0, trailingOpenWorkRun: nil)

    /// 進行中由来のアイテムへ付ける所属ターン番号（確定末尾の最終ターン）。
    var lastTurnIndex: Int? { turnAnchorIDs.isEmpty ? nil : turnAnchorIDs.count - 1 }
  }

  struct GroupDeliveryRecord {
    let index: Int
    let children: Set<String>
  }

  struct ScanInfo {
    let firstConnectedIndex: Int?
    let groupDeliveries: [String: [GroupDeliveryRecord]]
    let groupDiscardIndices: [Int]
    let latestGroupHeldIndex: [String: Int]
    let latestGroupMembershipByChild: [String: Int]
    let latestAskParentIndex: Int?
    let latestChildQuestionIdByChild: [String: String]

    func hasGroupDiscard(after index: Int) -> Bool {
      groupDiscardIndices.contains { $0 > index }
    }

    func nextGroupDiscard(after index: Int) -> Int {
      groupDiscardIndices.first { $0 > index } ?? Int.max
    }

    func hasLaterGroupDelivery(group: String, after index: Int) -> Bool {
      let limit = nextGroupDiscard(after: index)
      guard let records = groupDeliveries[group] else { return false }
      return records.contains { $0.index > index && $0.index < limit }
    }

    func hasLaterGroupDelivery(group: String, forChild childId: String, after index: Int) -> Bool {
      let limit = nextGroupDiscard(after: index)
      guard let records = groupDeliveries[group] else { return false }
      guard let nextDelivery = records.first(where: { $0.index > index && $0.index < limit }) else {
        return false
      }
      return nextDelivery.children.contains(childId)
    }
  }

  struct EntryCursor {
    let id: String
    let index: Int
    let scan: ScanInfo
  }

  struct MappedPiece {
    let id: String
    let isTurnAnchor: Bool
    let kind: HarnessStreamItem.Kind

    static func log(_ item: HarnessStreamLogItem) -> MappedPiece {
      MappedPiece(id: item.id, isTurnAnchor: false, kind: .log(item))
    }
  }

  /// 確定エントリ 1 件の写像結果。作業ステップ・表示片（空ならアイテムを出さない境界）・透過（境界にしない非表示）。
  enum CommittedMapping {
    case workStep(RawWorkStep)
    case pieces([MappedPiece])
    case transparent
  }

  @MainActor
  static func mapCommitted(
    _ rawEntries: [HarnessEntry],
    context: Context
  ) -> CommittedProjection {
    let entries = HarnessTranscript.applyToolContents(rawEntries)
    let scan = scanEntries(entries, isRootSession: context.isRootSession)
    var builder = CommittedItemsBuilder()
    var openRun: OpenWorkRun?

    for (entryIndex, entry) in entries.enumerated() {
      switch mapEntry(entry, at: entryIndex, scan: scan, context: context) {
      case .workStep(let step):
        var run = openRun ?? OpenWorkRun(startEntryIndex: entryIndex)
        run.append(step)
        openRun = run
      case .transparent:
        continue
      case .pieces(let pieces):
        if let run = openRun {
          builder.append(run.closedPieces())
          openRun = nil
        }
        builder.append(pieces)
      }
    }
    if let run = openRun {
      builder.append(run.closedPieces())
    }
    return CommittedProjection(
      items: builder.items,
      turnAnchorIDs: builder.turnAnchorIDs,
      nextEntryIndex: entries.count,
      trailingOpenWorkRun: openRun
    )
  }

  private static func scanEntries(_ entries: [HarnessEntry], isRootSession: Bool) -> ScanInfo {
    var firstConnected: Int?
    var deliveriesByGroup: [String: [GroupDeliveryRecord]] = [:]
    var discardIndices: [Int] = []
    var latestHeldByGroup: [String: Int] = [:]
    var latestMembership: [String: Int] = [:]
    var latestAskParent: Int?
    var latestChildQuestions: [String: String] = [:]

    for (index, entry) in entries.enumerated() {
      switch entry {
      case .connected:
        if firstConnected == nil { firstConnected = index }
      case .groupDelivered(let group, let children):
        deliveriesByGroup[group, default: []].append(
          GroupDeliveryRecord(index: index, children: Set(children)))
      case .groupHeld(let group, _):
        latestHeldByGroup[group] = index
      case .agentStarted(let info) where info.group != nil:
        latestMembership[info.child] = index
      case .agentResumed(let child, _, let group):
        latestChildQuestions.removeValue(forKey: child)
        if group != nil { latestMembership[child] = index }
      case .askParentAccepted:
        latestAskParent = index
      case .delivered(let items):
        for (subIndex, item) in items.enumerated() where item.kind == .childQuestion {
          if let childId = HarnessMessages.extractLeadingSessionId(from: item.summary) {
            latestChildQuestions[childId] = "c-\(index)-\(subIndex)"
          }
        }
      case .cancelled:
        discardIndices.append(index)
      case .outcome(.cancelled):
        discardIndices.append(index)
      case .outcome(.failed) where !isRootSession:
        discardIndices.append(index)
      default:
        break
      }
    }
    return ScanInfo(
      firstConnectedIndex: firstConnected,
      groupDeliveries: deliveriesByGroup,
      groupDiscardIndices: discardIndices,
      latestGroupHeldIndex: latestHeldByGroup,
      latestGroupMembershipByChild: latestMembership,
      latestAskParentIndex: latestAskParent,
      latestChildQuestionIdByChild: latestChildQuestions
    )
  }

  @MainActor
  private static func mapEntry(
    _ entry: HarnessEntry,
    at index: Int,
    scan: ScanInfo,
    context: Context
  ) -> CommittedMapping {
    let baseId = "c-\(index)"
    switch entry {
    case .tool(let tool):
      return .workStep(toolStep(tool, logId: baseId, isPending: false, context: context))
    case .toolContent(let toolId, let title, let content):
      return .workStep(
        orphanToolContentStep(
          toolId: toolId, title: title, content: content, at: index, context: context))
    case .thought(let text):
      return .workStep(thoughtStep(text: text, logId: baseId, isPending: false))
    case .skillAccepted(let skill, let args):
      return .workStep(skillStep(skill: skill, args: args, at: index))
    case .autoApproved(let title):
      return .workStep(autoApprovedStep(title: title, at: index))
    case .connected(let info) where index == scan.firstConnectedIndex && !info.resumed:
      return .transparent
    case .undelivered(let items) where items.isEmpty:
      return .transparent
    case .delivered(let items):
      return .pieces(
        items.enumerated().map { subIndex, item in
          mapDeliveredItem(
            id: "\(baseId)-\(subIndex)", item: item, scan: scan, context: context)
        })
    case .message(let text):
      let blocks = context.markdownBlocks(text)
      return .pieces([
        MappedPiece(id: baseId, isTurnAnchor: false, kind: .assistantMessage(blocks: blocks))
      ])
    case .agentStarted(let info):
      let cursor = EntryCursor(id: baseId, index: index, scan: scan)
      return .pieces([.log(mapAgentStarted(info: info, cursor: cursor, context: context))])
    case .agentResumed(let child, let kind, let group):
      let cursor = EntryCursor(id: baseId, index: index, scan: scan)
      return .pieces([
        .log(
          mapAgentResumed(
            child: child, childKind: kind, group: group, cursor: cursor, context: context))
      ])
    case .askParentAccepted, .askUserAccepted, .userAnswered, .toolRejected, .groupHeld,
      .groupDelivered, .model, .approvalPolicy, .parentHandoff, .deadlock, .outcome, .cancelled,
      .connected, .released, .undelivered:
      return .pieces(mapSystemLogEntry(entry, id: baseId, at: index, scan: scan, context: context))
    }
  }

  private static func mapSystemLogEntry(
    _ entry: HarnessEntry,
    id: String,
    at index: Int,
    scan: ScanInfo,
    context: Context
  ) -> [MappedPiece] {
    switch entry {
    case .askParentAccepted(let question):
      let waiting = scan.latestAskParentIndex == index && context.sessionWaits.contains(.parent)
      return [.log(mapAskParentAccepted(id: id, question: question, isWaiting: waiting))]
    case .askUserAccepted(let questionId, let questions):
      let waiting =
        context.activeInquiries.contains { $0.id == questionId }
        || context.sessionWaits.contains(.user(questionId))
      return [
        .log(
          mapAskUserAccepted(
            id: id, questionId: questionId, questions: questions, isWaiting: waiting))
      ]
    case .userAnswered(let questionId, let answers):
      return [.log(mapUserAnswered(id: id, questionId: questionId, answers: answers))]
    case .toolRejected(let tool, let error, let reason):
      return [.log(mapToolRejected(id: id, tool: tool, error: error, reason: reason))]
    case .groupHeld(let group, let waitingFor):
      let dot = groupHeldDot(group: group, at: index, scan: scan, context: context)
      return [.log(mapGroupHeld(id: id, group: group, waitingFor: waitingFor, dot: dot))]
    case .groupDelivered(let group, let children):
      return [.log(mapGroupDelivered(id: id, group: group, children: children, context: context))]
    case .model(let modelEntry):
      return [.log(mapModel(id: id, entry: modelEntry))]
    case .approvalPolicy(let policyEntry):
      return [.log(mapApprovalPolicy(id: id, entry: policyEntry))]
    case .parentHandoff(let handoff):
      return [.log(mapParentHandoff(id: id, entry: handoff))]
    case .deadlock(let waitingChildren):
      return [.log(mapDeadlock(id: id, waitingChildren: waitingChildren, context: context))]
    case .outcome(let outcome):
      return mapOutcome(id: id, outcome: outcome)
    case .cancelled(let cause, let waits):
      return [.log(mapCancelled(id: id, cause: cause, waits: waits))]
    case .connected(let info):
      return [.log(mapConnected(id: id, info: info))]
    case .released(let exited):
      return [.log(mapReleased(id: id, exited: exited))]
    case .undelivered(let items):
      return [.log(mapUndelivered(id: id, items: items))]
    case .delivered, .thought, .message, .tool, .toolContent, .skillAccepted, .autoApproved,
      .agentStarted, .agentResumed:
      return []
    }
  }

  private static func groupHeldDot(
    group: String,
    at index: Int,
    scan: ScanInfo,
    context: Context
  ) -> HarnessStreamLogItem.DotKind {
    if scan.hasLaterGroupDelivery(group: group, after: index) { return .done }
    if !scan.hasGroupDiscard(after: index),
      scan.latestGroupHeldIndex[group] == index,
      context.activeGroups.contains(where: { $0.name == group })
    {
      return .working
    }
    return .idle
  }
}

extension HarnessStreamEntryMapper {
  static func mapParentHandoff(id: String, entry: HarnessParentHandoffEntry) -> HarnessStreamLogItem
  {
    func label(_ kind: HarnessAgentKind, _ model: String?) -> String {
      let safeModel = HarnessTextSanitizer.sanitizeOptionalTitle(model)
      return [kind.rawValue, safeModel].compactMap { $0 }.joined(separator: " · ")
    }
    let main = "\(label(entry.fromKind, entry.fromModel)) → \(label(entry.toKind, entry.toModel))"
    return makeLog(
      id: id, dot: .done, verb: .raw("Model"), main: .raw(main),
      note: .key(.harnessLogNoteModelSwitched))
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
}

extension HarnessStreamEntryMapper {
  /// 表示片を所属ターン番号付きの表示アイテムへ積む。ターン起点の表示片でターン番号を進める。
  fileprivate struct CommittedItemsBuilder {
    var items: [HarnessStreamItem] = []
    var turnAnchorIDs: [String] = []
    private var currentTurnIndex: Int?

    mutating func append(_ pieces: [MappedPiece]) {
      for piece in pieces {
        if piece.isTurnAnchor {
          currentTurnIndex = turnAnchorIDs.count
          turnAnchorIDs.append(piece.id)
        }
        items.append(
          HarnessStreamItem(
            id: piece.id,
            turnIndex: currentTurnIndex,
            isTurnAnchor: piece.isTurnAnchor,
            kind: piece.kind
          )
        )
      }
    }
  }
}
