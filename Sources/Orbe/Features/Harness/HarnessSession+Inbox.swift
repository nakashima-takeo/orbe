import Foundation

struct HarnessInboxItem: Equatable, Sendable {
  enum SendNow: Equatable, Sendable {
    case none
    case steering
    case afterTurn
  }

  enum Recovery: Equatable, Sendable {
    case waitingEntryRecorded(connectionToken: UInt64, modelRevision: UInt64)
    case recoveredSameCandidate(connectionToken: UInt64, modelRevision: UInt64)
    case recoveredSwitched(connectionToken: UInt64, modelRevision: UInt64)

    func matches(connectionToken: UInt64, modelRevision: UInt64) -> Bool {
      switch self {
      case .waitingEntryRecorded(let token, let revision),
        .recoveredSameCandidate(let token, let revision),
        .recoveredSwitched(let token, let revision):
        token == connectionToken && revision == modelRevision
      }
    }

    var isRecoveredLaunch: Bool {
      switch self {
      case .waitingEntryRecorded: false
      case .recoveredSameCandidate, .recoveredSwitched: true
      }
    }

    var needsWaitingEntry: Bool {
      switch self {
      case .waitingEntryRecorded, .recoveredSameCandidate: false
      case .recoveredSwitched: true
      }
    }
  }

  var id = UUID()
  let delivery: HarnessDelivery
  var startsTurn: Bool
  var recovery: Recovery?
  var retryLimit: HarnessAgyManualRetry.Limit?
  var sendNow = SendNow.none

  var isSendNowTarget: Bool { delivery.kind.isUserInput && sendNow == .none }
}

extension HarnessSession {
  struct PartitionedInbox {
    let recoveredHumans: [HarnessDelivery]
    let removedControlMessages: Bool
  }

  func enqueue(
    id: UUID = UUID(), delivery: HarnessDelivery, answers: HarnessWait?, startsTurn: Bool,
    retryLimit: HarnessAgyManualRetry.Limit? = nil
  ) {
    if let answers { removeWait(answers) }
    let startsTurn = startsTurn && (delivery.kind.isUserInput || !awaitsInputAfterFailedSwitch)
    inbox.append(
      HarnessInboxItem(id: id, delivery: delivery, startsTurn: startsTurn, retryLimit: retryLimit))
    if isRoot, startsTurn {
      host?.onRootStartingInboxEnqueued()
    }
    if startsTurn {
      reconcile()
    }
  }

  func enqueueRestored(delivery: HarnessDelivery) {
    inbox.append(HarnessInboxItem(delivery: delivery, startsTurn: false))
  }

  func nonNoticeInboxDeliveries() -> [HarnessDelivery] {
    inbox.map(\.delivery).filter { $0.kind != .notice }
  }

  func insertBeforeQueued(_ items: [HarnessInboxItem]) {
    inbox.insert(contentsOf: items, at: inbox.prefix { $0.sendNow == .afterTurn }.count)
  }

  var awaitsInputAfterFailedSwitch: Bool {
    guard turn == nil,
      case .outcome(.cancelled(.modelSwitchFailed, _)) = transcript.committed.lastBoundary
    else { return false }
    return true
  }

  func refusesCancel(of itemId: UUID) -> Bool {
    guard let turn else { return false }
    return turn.steeringItemId == itemId
      || (turn.isHandingOff && inbox.contains { $0.id == itemId && $0.sendNow == .steering })
  }

  func cancelInput(_ itemId: UUID) -> Bool {
    guard !refusesCancel(of: itemId),
      let index = inbox.firstIndex(where: {
        $0.id == itemId && $0.delivery.kind.isUserInput
      })
    else { return false }
    inbox.remove(at: index)
    return true
  }

  func inboxSplitForNextTurn() -> (batch: [HarnessInboxItem], rest: [HarnessInboxItem]) {
    guard let index = inbox.firstIndex(where: { $0.delivery.cliCommandInput != nil }) else {
      return (inbox, [])
    }
    let preceding = inbox[..<index]
    if preceding.contains(where: { $0.startsTurn || $0.delivery.kind.isUserInput }) {
      return (Array(preceding), Array(inbox[index...]))
    }
    return ([inbox[index]], Array(preceding) + inbox[(index + 1)...])
  }

  func partitionInboxForQuiesce() -> PartitionedInbox {
    var recovered: [HarnessDelivery] = []
    var kept: [HarnessInboxItem] = []
    var removedControl = false
    for var item in inbox {
      switch item.delivery.kind {
      case .human, .skill:
        recovered.append(item.delivery)
      case .fromParent, .childQuestion:
        removedControl = true
      default:
        item.startsTurn = false
        kept.append(item)
      }
    }
    inbox = kept
    return PartitionedInbox(recoveredHumans: recovered, removedControlMessages: removedControl)
  }

  func renewNoticesAfterInterrupt() {
    inbox.removeAll { $0.delivery.kind == .notice }
    let entries = transcript.committed + [.cancelled(cause: .interrupt, waits: [])]
    for notice in entries.noticesForNextTurn {
      enqueue(delivery: notice, answers: nil, startsTurn: false)
    }
  }

  func scrubInboxForSubtreeQuiesce() -> Bool {
    var kept: [HarnessInboxItem] = []
    var removedControl = false
    for var item in inbox {
      switch item.delivery.kind {
      case .fromParent, .childQuestion:
        removedControl = true
      default:
        item.startsTurn = false
        kept.append(item)
      }
    }
    inbox = kept
    return removedControl
  }

  func takeHumanInputsDemotingOthers() -> [HarnessDelivery] {
    var recovered: [HarnessDelivery] = []
    var kept: [HarnessInboxItem] = []
    for var item in inbox {
      switch item.delivery.kind {
      case .human, .skill:
        recovered.append(item.delivery)
      default:
        item.startsTurn = false
        kept.append(item)
      }
    }
    inbox = kept
    return recovered
  }
}
