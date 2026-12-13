import Foundation

/// 確定履歴（22 種）および進行中エントリ（3 種）をストリーム表示アイテムへ変換する純関数群。
enum HarnessStreamEntryMapper {
  struct Context {
    let sessionId: String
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
  }

  struct ScanInfo {
    let firstConnectedIndex: Int?
    let groupDeliveredIndices: [String: [Int]]
    let latestGroupMembershipByChild: [String: Int]
    let latestAskParentIndex: Int?

    func hasLaterGroupDelivery(group: String, after index: Int) -> Bool {
      guard let indices = groupDeliveredIndices[group] else { return false }
      return indices.contains { $0 > index }
    }
  }

  struct EntryCursor {
    let id: String
    let index: Int
    let scan: ScanInfo
  }

  struct MappedPiece {
    let idSuffix: String?
    let isTurnAnchor: Bool
    let kind: HarnessStreamItem.Kind

    static func log(_ item: HarnessStreamLogItem, idSuffix: String? = nil) -> MappedPiece {
      MappedPiece(idSuffix: idSuffix, isTurnAnchor: false, kind: .log(item))
    }
  }

  @MainActor
  static func mapCommitted(
    _ rawEntries: [HarnessEntry],
    context: Context
  ) -> CommittedProjection {
    let entries = HarnessTranscript.applyToolContents(rawEntries)
    let scan = scanEntries(entries)
    var items: [HarnessStreamItem] = []
    var turnAnchorIDs: [String] = []
    var currentTurnIndex: Int?

    for (entryIndex, entry) in entries.enumerated() {
      let pieces = mapEntry(entry, at: entryIndex, scan: scan, context: context)
      for piece in pieces {
        let itemId = piece.idSuffix.map { "c-\(entryIndex)-\($0)" } ?? "c-\(entryIndex)"
        if piece.isTurnAnchor {
          currentTurnIndex = turnAnchorIDs.count
          turnAnchorIDs.append(itemId)
        }
        items.append(
          HarnessStreamItem(
            id: itemId,
            displayIndex: items.count,
            turnIndex: currentTurnIndex,
            isTurnAnchor: piece.isTurnAnchor,
            kind: piece.kind
          )
        )
      }
    }
    return CommittedProjection(items: items, turnAnchorIDs: turnAnchorIDs)
  }

  static func mapPending(
    _ pendingEntries: [HarnessPendingEntry],
    context: Context
  ) -> [HarnessStreamItem] {
    pendingEntries.enumerated().map { index, entry in
      switch entry {
      case .tool(let tool):
        let id = "p-tool-\(tool.id)"
        let log = mapToolLog(id: id, tool: tool, isPending: true, context: context)
        return HarnessStreamItem(
          id: id, displayIndex: nil, turnIndex: nil, isTurnAnchor: false, kind: .log(log))
      case .thought(let text):
        return HarnessStreamItem(
          id: "p-thought-\(index)", displayIndex: nil, turnIndex: nil, isTurnAnchor: false,
          kind: .thought(text: text))
      case .message(let text):
        return HarnessStreamItem(
          id: "p-message-\(index)", displayIndex: nil, turnIndex: nil, isTurnAnchor: false,
          kind: .assistantMessage(blocks: context.markdownBlocks(text)))
      }
    }
  }

  static func extractLeadingSessionId(from summary: String) -> String? {
    guard summary.first == "s" else { return nil }
    let digits = summary.dropFirst().prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty else { return nil }
    let remainder = summary.dropFirst(1 + digits.count)
    if let next = remainder.first, next.isASCII, next.isLetter || next.isNumber || next == "_" {
      return nil
    }
    return "s\(digits)"
  }

  private static func scanEntries(_ entries: [HarnessEntry]) -> ScanInfo {
    var firstConnected: Int?
    var deliveredByGroup: [String: [Int]] = [:]
    var latestMembership: [String: Int] = [:]
    var latestAskParent: Int?

    for (index, entry) in entries.enumerated() {
      switch entry {
      case .connected:
        if firstConnected == nil { firstConnected = index }
      case .groupDelivered(let group, _):
        deliveredByGroup[group, default: []].append(index)
      case .agentStarted(let info) where info.group != nil:
        latestMembership[info.child] = index
      case .agentResumed(let child, _, let group) where group != nil:
        latestMembership[child] = index
      case .askParentAccepted:
        latestAskParent = index
      default:
        break
      }
    }
    return ScanInfo(
      firstConnectedIndex: firstConnected,
      groupDeliveredIndices: deliveredByGroup,
      latestGroupMembershipByChild: latestMembership,
      latestAskParentIndex: latestAskParent
    )
  }

  private static func mapEntry(
    _ entry: HarnessEntry,
    at index: Int,
    scan: ScanInfo,
    context: Context
  ) -> [MappedPiece] {
    let baseId = "c-\(index)"
    switch entry {
    case .delivered(let items):
      return mapDelivered(items, baseId: baseId, context: context)
    case .thought(let text):
      return [MappedPiece(idSuffix: nil, isTurnAnchor: false, kind: .thought(text: text))]
    case .message(let text):
      let blocks = context.markdownBlocks(text)
      return [
        MappedPiece(idSuffix: nil, isTurnAnchor: false, kind: .assistantMessage(blocks: blocks))
      ]
    case .tool(let tool):
      return [.log(mapToolLog(id: baseId, tool: tool, isPending: false, context: context))]
    case .toolContent(let id, let title, let content):
      return [
        .log(
          mapOrphanToolContent(
            logId: baseId, toolId: id, title: title, content: content, context: context))
      ]
    case .skillAccepted(let skill, let args):
      return [.log(mapSkillAccepted(id: baseId, skill: skill, args: args))]
    case .agentStarted(let info):
      let cursor = EntryCursor(id: baseId, index: index, scan: scan)
      return [.log(mapAgentStarted(info: info, cursor: cursor, context: context))]
    case .agentResumed(let child, let kind, let group):
      let cursor = EntryCursor(id: baseId, index: index, scan: scan)
      return [
        .log(
          mapAgentResumed(
            child: child, childKind: kind, group: group, cursor: cursor, context: context))
      ]
    case .askParentAccepted, .askUserAccepted, .userAnswered, .toolRejected, .autoApproved,
      .groupHeld, .groupDelivered, .model, .deadlock, .outcome, .cancelled, .connected,
      .released, .undelivered:
      return mapSystemLogEntry(entry, id: baseId, at: index, scan: scan, context: context)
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
    case .autoApproved(let title):
      return [.log(mapAutoApproved(id: id, title: title))]
    case .groupHeld(let group, let waitingFor):
      let delivered = scan.hasLaterGroupDelivery(group: group, after: index)
      return [
        .log(mapGroupHeld(id: id, group: group, waitingFor: waitingFor, isDelivered: delivered))
      ]
    case .groupDelivered(let group, let children):
      return [.log(mapGroupDelivered(id: id, group: group, children: children, context: context))]
    case .model(let modelEntry):
      return [.log(mapModel(id: id, entry: modelEntry))]
    case .deadlock(let waitingChildren):
      return [.log(mapDeadlock(id: id, waitingChildren: waitingChildren, context: context))]
    case .outcome(let outcome):
      return mapOutcome(id: id, outcome: outcome).map { [.log($0)] } ?? []
    case .cancelled(let cause, let waits):
      return [.log(mapCancelled(id: id, cause: cause, waits: waits))]
    case .connected(let info):
      if index == scan.firstConnectedIndex, !info.resumed { return [] }
      return [.log(mapConnected(id: id, info: info))]
    case .released(let exited):
      return [.log(mapReleased(id: id, exited: exited))]
    case .undelivered(let items):
      guard !items.isEmpty else { return [] }
      return [.log(mapUndelivered(id: id, items: items))]
    case .delivered, .thought, .message, .tool, .toolContent, .skillAccepted, .agentStarted,
      .agentResumed:
      return []
    }
  }

  private static func mapDelivered(
    _ items: [HarnessDeliveredItem],
    baseId: String,
    context: Context
  ) -> [MappedPiece] {
    items.enumerated().map { subIndex, item in
      let suffix = "\(subIndex)"
      let itemId = "\(baseId)-\(suffix)"
      switch item.kind {
      case .human:
        return MappedPiece(
          idSuffix: suffix, isTurnAnchor: context.isRootSession,
          kind: .userTurn(skill: nil, text: item.shown))
      case .skill:
        let parsed = parseSkillTurn(summary: item.summary, shown: item.shown)
        return MappedPiece(
          idSuffix: suffix, isTurnAnchor: context.isRootSession,
          kind: .userTurn(skill: parsed.skill, text: parsed.text))
      case .fromParent:
        return MappedPiece(
          idSuffix: suffix, isTurnAnchor: !context.isRootSession,
          kind: .userTurn(skill: nil, text: item.shown))
      case .childDone, .childFailed, .childQuestion, .userAnswer, .notice:
        return .log(mapDeliveredLog(id: itemId, item: item, context: context), idSuffix: suffix)
      }
    }
  }

  private static func parseSkillTurn(
    summary: String,
    shown: String
  ) -> (skill: String?, text: String) {
    let tag: String? =
      summary.hasPrefix("/") ? summary : (summary.isEmpty ? nil : "/\(summary)")
    guard let tag else { return (nil, shown) }
    if shown == tag { return (tag, "") }
    if shown.hasPrefix(tag) {
      let rest = shown.dropFirst(tag.count)
      if let first = rest.first, first.isWhitespace {
        return (tag, rest.trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }
    return (tag, shown)
  }
}
