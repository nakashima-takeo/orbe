import Foundation

enum HarnessStreamEntryMapper {
  static let maxBodyBlocks = 16
  static let maxBodyTextBytes = 64 * 1024
  static let maxBodyTextLines = 400
  static let maxBodyScanScalars = maxBodyTextBytes * 8

  struct Context {
    let isRootSession: Bool
    let sessionsById: [String: HarnessStreamSessionSummary]
    let activeGroups: [HarnessGroupTracker.GroupSnapshot]
    let markdownBlocks: (String) -> [HarnessMarkdownBlock]
    let diffResult: (String?, String) -> HarnessDiffResult
    var sessionKind: HarnessAgentKind?
    var isWaitingRecovery = false
  }

  struct CommittedProjection {
    let items: [HarnessStreamItem]
    let turnAnchorIDs: [String]
    let turnRecords: [CommittedTurnRecord]

    static let empty = CommittedProjection(items: [], turnAnchorIDs: [], turnRecords: [])

    var lastTurnIndex: Int? { turnAnchorIDs.isEmpty ? nil : turnAnchorIDs.count - 1 }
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

  enum MappedElement {
    case workStep(RawWorkStep)
    case piece(MappedPiece)
  }

  enum CommittedMapping {
    case elements([MappedElement])
    case transparent

    static func workStep(_ step: RawWorkStep) -> Self { .elements([.workStep(step)]) }
    static func pieces(_ pieces: [MappedPiece]) -> Self { .elements(pieces.map { .piece($0) }) }
    static let boundary: Self = .elements([])
  }

  static func startEntryIndex(ofLogId logId: String) -> Int? {
    logId.split(separator: "-").dropFirst().first.flatMap { Int($0) }
  }

  @MainActor
  static func mapCommitted(
    _ rawEntries: [HarnessEntry],
    context: Context,
    previousBodies: [String: HarnessStreamLogItem.Body] = [:]
  ) -> CommittedProjection {
    let entries = HarnessTranscript.applyToolContents(rawEntries)
    let scan = scanEntries(entries, isRootSession: context.isRootSession)
    var builder = CommittedItemsBuilder(previousBodies: previousBodies)
    var openRun: OpenWorkRun?
    var turns = TurnRecordCollector(initialKind: scan.firstHandoffFromKind ?? context.sessionKind)

    for (entryIndex, entry) in entries.enumerated() {
      turns.observe(entry: entry)
      switch mapEntry(entry, at: entryIndex, scan: scan, context: context) {
      case .transparent:
        continue
      case .elements(let elements):
        if elements.isEmpty {
          if let run = openRun {
            builder.append(run)
            openRun = nil
          }
          continue
        }
        for element in elements {
          switch element {
          case .workStep(let step):
            var run =
              openRun
              ?? OpenWorkRun(
                startEntryIndex: entryIndex,
                startSubIndex: step.startSubIndex
              )
            run.append(step)
            openRun = run
          case .piece(let piece):
            if let run = openRun {
              builder.append(run)
              openRun = nil
            }
            builder.append([piece])
            turns.observe(pieces: [piece])
          }
        }
      }
    }
    if let run = openRun {
      builder.append(run)
    }
    return CommittedProjection(
      items: builder.items,
      turnAnchorIDs: builder.turnAnchorIDs,
      turnRecords: turns.records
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
      return .workStep(toolStep(tool, logId: baseId, context: context))
    case .toolContent(let toolId, let title, let content):
      return .workStep(
        orphanToolContentStep(
          toolId: toolId, title: title, content: content, at: index, context: context))
    case .thought(let text):
      return .workStep(thoughtStep(text: text, logId: baseId))
    case .skillAccepted(let skill, let args):
      return .workStep(skillStep(skill: skill, args: args, at: index))
    case .autoApproved(let title):
      return .workStep(autoApprovedStep(title: title, at: index))
    case .agentStarted(let info):
      let cursor = EntryCursor(id: baseId, index: index, scan: scan)
      return .workStep(agentStartedStep(info: info, cursor: cursor, context: context))
    case .agentResumed(let child, let kind, let group, _):
      let cursor = EntryCursor(id: baseId, index: index, scan: scan)
      return .workStep(
        agentResumedStep(
          child: child, childKind: kind, group: group, cursor: cursor, context: context))
    case .askParentAccepted(let question):
      return .workStep(askParentStep(question: question, at: index))
    case .askUserAccepted(let questionId, let questions):
      return .workStep(askUserStep(questionId: questionId, questions: questions, at: index))
    case .userAnswered(let questionId, let answers):
      return .workStep(userAnsweredStep(questionId: questionId, answers: answers, at: index))
    case .groupHeld(let group, let waitingFor):
      return .workStep(groupHeldStep(group: group, waitingFor: waitingFor, at: index))
    case .groupDelivered(let group, let children):
      return .workStep(
        groupDeliveredStep(group: group, children: children, at: index, context: context))
    case .connected(let info)
    where info.excludedMCPServers.isEmpty
      && ((index == scan.firstConnectedIndex && !info.resumed)
        || (!context.isRootSession && info.resumed)):
      return .transparent
    case .undelivered(let items) where items.isEmpty:
      return .transparent
    case .released, .contextPosition, .rewound:
      return .transparent
    case .delivered(let items, _):
      guard !items.isEmpty else { return .transparent }
      return .elements(
        items.enumerated().map { subIndex, item in
          mapDeliveredElement(
            entryIndex: index, subIndex: subIndex, item: item, context: context)
        })
    case .message(let text):
      return .pieces([messagePiece(id: baseId, text: text, context: context)])
    case .outcome(let outcome):
      return mapOutcomeEntry(id: baseId, outcome: outcome)
    case .toolRejected, .model, .approvalPolicy, .parentHandoff, .fallbackExhausted, .deadlock,
      .cancelled, .connected, .undelivered:
      return .pieces(mapSystemLogEntry(entry, id: baseId, at: index, scan: scan, context: context))
    }
  }

  @MainActor
  private static func messagePiece(id: String, text: String, context: Context) -> MappedPiece {
    MappedPiece(
      id: id, isTurnAnchor: false,
      kind: .assistantMessage(blocks: context.markdownBlocks(text), copySource: text))
  }

  private static func mapSystemLogEntry(
    _ entry: HarnessEntry,
    id: String,
    at index: Int,
    scan: ScanInfo,
    context: Context
  ) -> [MappedPiece] {
    switch entry {
    case .toolRejected(let tool, let error, let reason):
      return [.log(mapToolRejected(id: id, tool: tool, error: error, reason: reason))]
    case .model(let modelEntry):
      return [.log(mapModel(id: id, entry: modelEntry))]
    case .approvalPolicy(let policyEntry):
      return [.log(mapApprovalPolicy(id: id, entry: policyEntry))]
    case .parentHandoff(let handoff):
      return [
        MappedPiece(
          id: id, isTurnAnchor: false,
          kind: .parentHandoff(mapParentHandoff(id: id, entry: handoff, context: context)))
      ]
    case .fallbackExhausted(let exhausted):
      let waiting = scan.openRecoveryWaitIndex == index && context.isWaitingRecovery
      return [
        .log(
          mapFallbackExhausted(
            id: id, mode: exhausted.mode, detail: exhausted.detail, isWaiting: waiting))
      ]
    case .deadlock(let waitingChildren):
      return [.log(mapDeadlock(id: id, waitingChildren: waitingChildren, context: context))]
    case .cancelled(let cause, let waits):
      return [.log(mapCancelled(id: id, cause: cause, waits: waits))]
    case .connected(let info):
      return [.log(mapConnected(id: id, info: info))]
    case .undelivered(let items):
      return [.log(mapUndelivered(id: id, items: items))]
    case .delivered, .thought, .message, .tool, .toolContent, .skillAccepted, .autoApproved,
      .agentStarted, .agentResumed, .askParentAccepted, .askUserAccepted, .userAnswered,
      .groupHeld, .groupDelivered, .outcome, .released, .contextPosition, .rewound:
      return []
    }
  }
}

extension HarnessStreamEntryMapper {
  fileprivate struct CommittedItemsBuilder {
    let previousBodies: [String: HarnessStreamLogItem.Body]
    var items: [HarnessStreamItem] = []
    var turnAnchorIDs: [String] = []
    private var currentTurnIndex: Int?

    init(previousBodies: [String: HarnessStreamLogItem.Body]) {
      self.previousBodies = previousBodies
    }

    mutating func append(_ run: OpenWorkRun) {
      guard run.hasPrimaryStep else {
        append(run.rawSteps.map { .log($0.log) })
        return
      }
      let group = makeWorkGroup(
        id: run.groupId, rawSteps: run.rawSteps, previousBodies: previousBodies)
      append([MappedPiece(id: group.id, isTurnAnchor: false, kind: .workGroup(group))])
    }

    mutating func append(_ pieces: [MappedPiece]) {
      for piece in pieces {
        if piece.isTurnAnchor {
          currentTurnIndex = turnAnchorIDs.count
          turnAnchorIDs.append(piece.id)
        }
        let kind: HarnessStreamItem.Kind
        if case .log(let log) = piece.kind, let previous = previousBodies[log.id] {
          kind = .log(log.identified(by: log.id, previous: previous))
        } else {
          kind = piece.kind
        }
        items.append(
          HarnessStreamItem(
            id: piece.id,
            turnIndex: currentTurnIndex,
            isTurnAnchor: piece.isTurnAnchor,
            kind: kind
          )
        )
      }
    }
  }
}
