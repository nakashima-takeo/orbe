import Foundation

/// 確定エントリ列の事前走査（グループ配信・破棄の位置、最新の質問・回復待ちの位置など、後続を見て決める表示の材料）。
extension HarnessStreamEntryMapper {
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
    let firstHandoffFromKind: HarnessAgentKind?
    /// まだ解消していない最新の回復待ちログの位置（後続に切替・配信・ターン終端があれば `nil`）。
    let openRecoveryWaitIndex: Int?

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

  static func scanEntries(_ entries: [HarnessEntry], isRootSession: Bool) -> ScanInfo {
    var firstConnected: Int?
    var deliveriesByGroup: [String: [GroupDeliveryRecord]] = [:]
    var discardIndices: [Int] = []
    var latestHeldByGroup: [String: Int] = [:]
    var latestMembership: [String: Int] = [:]
    var latestAskParent: Int?
    var latestChildQuestions: [String: String] = [:]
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
      case .groupHeld(let group, _):
        latestHeldByGroup[group] = index
      case .agentStarted(let info) where info.group != nil:
        latestMembership[info.child] = index
      case .agentResumed(let child, _, let group):
        latestChildQuestions.removeValue(forKey: child)
        if group != nil { latestMembership[child] = index }
      case .askParentAccepted:
        latestAskParent = index
      case .fallbackExhausted(let exhausted) where exhausted.mode == .waitingRecovery:
        openRecoveryWait = index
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
      latestChildQuestionIdByChild: latestChildQuestions,
      firstHandoffFromKind: firstHandoffFromKind,
      openRecoveryWaitIndex: openRecoveryWait
    )
  }

  /// 回復待ちを解消したことを示すエントリ（切替・接続・配信・ターン終端）。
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
