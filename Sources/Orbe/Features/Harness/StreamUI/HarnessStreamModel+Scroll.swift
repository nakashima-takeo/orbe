import SwiftUI

/// スクロール中の `@Observable` 再描画を避けるためのセッション別スクロール追跡器。
final class HarnessSessionScrollTracker {
  var visibleDisplayIndices: Set<Int> = []
  var lastJumpedTurnIndex: Int?
  var isPinnedToBottom = true

  var topVisibleDisplayIndex: Int? { visibleDisplayIndices.min() }
}

/// セッション別のスクロール追跡・ターンジャンプ・スクロール要求。
extension HarnessStreamModel {
  func jumpTurn(_ direction: HarnessTurnDirection) {
    guard case .stream = screenMode else { return }
    let sid = activeDisplayedSessionId
    let tracker = scrollTracker(for: sid)
    let topVisible: HarnessTurnNavigator.VisibleItem?
    if let idx = tracker.topVisibleDisplayIndex, displayedCommittedItems.indices.contains(idx) {
      let item = displayedCommittedItems[idx]
      topVisible = HarnessTurnNavigator.VisibleItem(
        turnIndex: item.turnIndex, isTurnAnchor: item.isTurnAnchor)
    } else {
      topVisible = nil
    }
    guard
      let target = HarnessTurnNavigator.nextTarget(
        direction: direction,
        turnAnchorIDs: displayedTurnAnchorIDs,
        topVisibleItem: topVisible,
        lastJumpedIndex: tracker.lastJumpedTurnIndex
      )
    else { return }

    tracker.lastJumpedTurnIndex = target.index
    tracker.isPinnedToBottom = false
    requestScroll(to: target.id, anchor: .top, animated: true, in: sid)
  }

  func updateItemVisibility(displayIndex: Int, isVisible: Bool, in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    if isVisible {
      tracker.visibleDisplayIndices.insert(displayIndex)
    } else {
      tracker.visibleDisplayIndices.remove(displayIndex)
    }
  }

  func markUserScrollStarted(in sessionId: String) {
    scrollTracker(for: sessionId).lastJumpedTurnIndex = nil
    sessionStates[sessionId]?.scrollRequest = nil
  }

  func updateBottomPin(_ pinned: Bool, in sessionId: String) {
    scrollTracker(for: sessionId).isPinnedToBottom = pinned
  }

  func consumeScrollRequest(serial: UInt64, in sessionId: String) {
    if sessionStates[sessionId]?.scrollRequest?.serial == serial {
      sessionStates[sessionId]?.scrollRequest = nil
    }
  }

  func scrollTracker(for sessionId: String) -> HarnessSessionScrollTracker {
    if let existing = scrollTrackers[sessionId] { return existing }
    let created = HarnessSessionScrollTracker()
    scrollTrackers[sessionId] = created
    return created
  }

  func requestScroll(
    to targetId: String,
    anchor: UnitPoint,
    animated: Bool = false,
    in sessionId: String
  ) {
    serialCounter &+= 1
    var state = sessionStates[sessionId] ?? HarnessSessionViewState()
    state.scrollRequest = HarnessScrollRequest(
      targetId: targetId, anchor: anchor, animated: animated, serial: serialCounter)
    sessionStates[sessionId] = state
  }
}
