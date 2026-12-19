import Foundation

/// 受信箱の整理（停止・局所停止・全候補枯渇の即停止）。
extension HarnessSession {
  struct PartitionedInbox {
    let recoveredHumans: [HarnessDelivery]
    let removedControlMessages: Bool
  }

  /// `quiesce` 用に受信箱を整理する（`human`/`skill` 回収、`fromParent`/`childQuestion` 削除、他は `startsTurn = false`）。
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

  /// サブツリー局所停止用に `fromParent`/`childQuestion` を削除し、他を `startsTurn = false` にする。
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

  /// 利用者入力（`human`/`skill`）を取り出し、それ以外は開始しない配信として残す（全候補枯渇の即停止・手動切替）。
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
