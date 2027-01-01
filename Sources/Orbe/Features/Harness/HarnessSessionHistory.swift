import Foundation

struct HarnessSessionHistory: Equatable, Sendable {
  let id: String
  let seq: Int
  let parentId: String?
  var kind: HarnessAgentKind
  var model: String?
  var desiredEffort: String?
  let agentIdentity: HarnessAgentIdentity?
  let canSpawnChild: Bool
  let isResumable: Bool
  var isReportAwaited = false
  var entries: [HarnessEntry]
  var inbox: [HarnessDelivery] = []
  var waits: [HarnessWait] = []
}

extension HarnessSession {
  var history: HarnessSessionHistory {
    HarnessSessionHistory(
      id: id, seq: seq, parentId: parentId, kind: kind, model: currentModel,
      desiredEffort: desiredEffort, agentIdentity: agentIdentity,
      canSpawnChild: canSpawnChildByDepth,
      isResumable: !isInitialConnectFailure && agentSessionId?.isEmpty == false,
      isReportAwaited: parent?.waitsFor(.child(id)) == true && !waitsFor(.parent),
      entries: transcript.committed, inbox: inbox.map(\.delivery), waits: waits)
  }
}

enum HarnessContextEnd: Equatable, Sendable {
  case position(HarnessContextPosition)
  case empty
  case unknown
}

extension BidirectionalCollection where Element == HarnessEntry {
  var contextEnd: HarnessContextEnd {
    for index in indices.reversed() {
      switch self[index] {
      case .contextPosition(let position), .rewound(let position): return .position(position)
      case .parentHandoff: return .empty
      case .tool, .toolContent: if !self[..<index].followsTurnEnd { return .unknown }
      default: if self[index].isAgentOutput { return .unknown }
      }
    }
    return .empty
  }

  var entriesSinceContextEnd: SubSequence {
    let end = lastIndex { entry in
      switch entry {
      case .contextPosition, .rewound, .parentHandoff: true
      default: false
      }
    }
    return self[(end.map(index(after:)) ?? startIndex)...]
  }

  var endsInsideTurn: Bool {
    for entry in reversed() {
      switch entry {
      case .delivered: return true
      case .outcome, .cancelled: return false
      default: continue
      }
    }
    return false
  }

  private var followsTurnEnd: Bool {
    for entry in reversed() {
      switch entry {
      case .outcome: return true
      case .delivered, .parentHandoff: return false
      default: continue
      }
    }
    return false
  }

  func opening(ofSaved sessionId: String, kind: HarnessAgentKind) -> HarnessSessionOpening {
    for entry in reversed() {
      switch entry {
      case .delivered, .parentHandoff:
        return .resume(sessionId: sessionId)
      case .rewound(let position):
        return .fork(position)
      case .contextPosition(let position):
        return position.kind == kind && position.sessionId == sessionId
          ? .resume(sessionId: sessionId) : .fork(position)
      default:
        continue
      }
    }
    return .resume(sessionId: sessionId)
  }
}

extension HarnessEntry {
  fileprivate var isAgentOutput: Bool {
    switch self {
    case .message, .thought, .tool, .toolContent, .skillAccepted, .agentStarted, .agentResumed,
      .askParentAccepted, .askUserAccepted, .toolRejected, .autoApproved:
      true
    case .connected, .released, .delivered, .undelivered, .userAnswered, .groupHeld,
      .groupDelivered, .model, .approvalPolicy, .parentHandoff, .fallbackExhausted, .deadlock,
      .outcome, .cancelled, .contextPosition, .rewound:
      false
    }
  }
}
