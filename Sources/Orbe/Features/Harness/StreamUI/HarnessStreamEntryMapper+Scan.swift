import Foundation

extension HarnessStreamEntryMapper {
  struct GroupDeliveryRecord {
    let index: Int
    let children: Set<String>
  }

  struct ScanInfo {
    let firstConnectedIndex: Int?
    let groupDeliveries: [String: [GroupDeliveryRecord]]
    let groupDiscardIndices: [Int]
    let latestGroupMembershipByChild: [String: Int]
    let firstHandoffFromKind: HarnessAgentKind?
    let openRecoveryWaitIndex: Int?

    func hasGroupDiscard(after index: Int) -> Bool {
      groupDiscardIndices.contains { $0 > index }
    }

    func nextGroupDiscard(after index: Int) -> Int {
      groupDiscardIndices.first { $0 > index } ?? Int.max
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

  static func scanEntries(_ entries: [HarnessEntry], isRootSession: Bool) -> ScanInfo {
    var firstConnected: Int?
    var deliveriesByGroup: [String: [GroupDeliveryRecord]] = [:]
    var discardIndices: [Int] = []
    var latestMembership: [String: Int] = [:]
    var firstHandoffFromKind: HarnessAgentKind?
    var openRecoveryWait: Int?

    for (index, entry) in entries.enumerated() {
      if settlesRecoveryWait(entry) { openRecoveryWait = nil }
      switch entry {
      case .connected:
        if firstConnected == nil { firstConnected = index }
      case .parentHandoff(let handoff):
        if firstHandoffFromKind == nil { firstHandoffFromKind = handoff.fromKind }
      case .groupDelivered(let group, let children):
        deliveriesByGroup[group, default: []].append(
          GroupDeliveryRecord(index: index, children: Set(children)))
      case .agentStarted(let info) where info.group != nil:
        latestMembership[info.child] = index
      case .agentResumed(let child, _, let group, _) where group != nil:
        latestMembership[child] = index
      case .fallbackExhausted(let exhausted) where exhausted.mode == .waitingRecovery:
        openRecoveryWait = index
      case .cancelled:
        discardIndices.append(index)
      case .outcome(.cancelled(_, let waits)) where waits.isEmpty:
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
      latestGroupMembershipByChild: latestMembership,
      firstHandoffFromKind: firstHandoffFromKind,
      openRecoveryWaitIndex: openRecoveryWait
    )
  }

  private static func settlesRecoveryWait(_ entry: HarnessEntry) -> Bool {
    switch entry {
    case .parentHandoff, .outcome, .cancelled, .delivered, .connected:
      true
    case .model(let model):
      model.result == .switched
    default:
      false
    }
  }
}
