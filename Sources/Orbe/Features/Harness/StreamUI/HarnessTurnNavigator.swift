import Foundation

enum HarnessTurnDirection: Equatable, Sendable {
  case previous
  case next
}

/// 画面外で陳腐化する座標辞書を持たず、最上可視アイテムの所属ターン番号だけで次ターゲットを決める純関数。
enum HarnessTurnNavigator {
  struct VisibleItem: Equatable, Sendable {
    let turnIndex: Int?
    let isTurnAnchor: Bool
  }

  struct Target: Equatable, Sendable {
    let index: Int
    let id: String
  }

  static func nextTarget(
    direction: HarnessTurnDirection,
    turnAnchorIDs: [String],
    topVisibleItem: VisibleItem?,
    lastJumpedIndex: Int?
  ) -> Target? {
    guard !turnAnchorIDs.isEmpty else { return nil }
    let lastIndex = turnAnchorIDs.count - 1
    let targetIndex: Int

    if let last = lastJumpedIndex, turnAnchorIDs.indices.contains(last) {
      targetIndex = direction == .previous ? max(0, last - 1) : min(lastIndex, last + 1)
    } else if let top = topVisibleItem {
      if let turn = top.turnIndex {
        let clamped = min(max(0, turn), lastIndex)
        switch direction {
        case .previous:
          targetIndex = top.isTurnAnchor ? max(0, clamped - 1) : clamped
        case .next:
          targetIndex = min(lastIndex, clamped + 1)
        }
      } else {
        targetIndex = 0
      }
    } else {
      targetIndex = direction == .previous ? lastIndex : 0
    }

    return Target(index: targetIndex, id: turnAnchorIDs[targetIndex])
  }
}
